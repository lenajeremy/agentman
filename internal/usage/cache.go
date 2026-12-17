package usage

import (
	"bufio"
	"encoding/gob"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

const (
	usageCacheVersion      = 1
	usageCacheSaveInterval = 15 * time.Second
)

const (
	spendFlagLong    uint8 = 1 << 0
	spendFlagFast    uint8 = 1 << 1
	spendFlagAdvisor uint8 = 1 << 2
)

type diskCache struct {
	Version     int
	ZoneSig     string
	Claude      diskLogs
	Codex       diskLogs
	OpenCode    diskOpenCode
	Antigravity []diskAntigravityDB
	Muse        []diskMuseLog
	Kiro        []diskKiroChat
}

type diskLogs struct {
	Labels []diskLabel
	Files  []diskFileState
}

type diskLabel struct {
	Agent    protocol.Kind
	Provider string
	Model    string
	Session  string
	Limit    int64
}

type diskSpend struct {
	At      int64
	Label   int32
	Key     uint64
	Tokens  protocol.Tokens
	Write1h int64
	Credits float64
	Flags   uint8
}

type diskWritten struct {
	Key    uint64
	At     int32
	Output int32
}

type diskFileState struct {
	Path        string
	Size        int64
	ModUnixNano int64
	Offset      int64
	Skipped     int
	First       int64
	Slots       []diskSpend
	Calls       []diskSpend
	Keys        []diskWritten
	Total       protocol.Tokens
	Counted     bool
	Model       string
}

type diskOpenCode struct {
	Fingerprint string
	Records     []Record
	Skipped     int
}

type diskAntigravityCall struct {
	Record Record
	Keys   []string
	Timed  int
}

type diskAntigravityDB struct {
	Path        string
	Fingerprint string
	Calls       []diskAntigravityCall
	Err         bool
}

type diskMuseLog struct {
	Path        string
	Size        int64
	ModUnixNano int64
	Records     []Record
	Bad         bool
	Helper      bool
}

type diskKiroChat struct {
	Path        string
	Size        int64
	ModUnixNano int64
	Records     []Record
	Bad         bool
}

// zoneSig fingerprints a time.Location's DST offsets so cached hour/half-hour
// slots are only reused when the local clock cuts slots identically.
func zoneSig(loc *time.Location) string {
	if loc == nil {
		loc = time.Local
	}
	jan := time.Date(2026, 1, 1, 12, 0, 0, 0, loc)
	jul := time.Date(2026, 7, 1, 12, 0, 0, 0, loc)
	n1, o1 := jan.Zone()
	n2, o2 := jul.Zone()
	return fmt.Sprintf("%s|%s:%d|%s:%d", loc.String(), n1, o1, n2, o2)
}

func (s *Scanner) loadCacheLocked(loc *time.Location) {
	if s.cachePath == "" || s.cacheLoaded {
		return
	}
	s.cacheLoaded = true
	f, err := os.Open(s.cachePath)
	if err != nil {
		return
	}
	defer f.Close()
	var c diskCache
	if err := gob.NewDecoder(bufio.NewReaderSize(f, 256<<10)).Decode(&c); err != nil {
		return
	}
	if c.Version != usageCacheVersion {
		return
	}
	if c.ZoneSig == zoneSig(loc) {
		s.claude.restore(c.Claude, loc)
		s.codex.restore(c.Codex, loc)
	}
	s.openCode.restore(c.OpenCode)
	s.antigravity.restore(c.Antigravity)
	s.muse.restore(c.Muse)
	s.kiro.restore(c.Kiro)
}

func (s *Scanner) isDirtyLocked() bool {
	return s.claude.dirty || s.codex.dirty || s.openCode.dirty || s.antigravity.dirty || s.muse.dirty || s.kiro.dirty
}

func (s *Scanner) clearDirtyLocked() {
	s.claude.dirty = false
	s.codex.dirty = false
	s.openCode.dirty = false
	s.antigravity.dirty = false
	s.muse.dirty = false
	s.kiro.dirty = false
}

func (s *Scanner) snapshotCacheLocked(loc *time.Location) *diskCache {
	return &diskCache{
		Version:     usageCacheVersion,
		ZoneSig:     zoneSig(loc),
		Claude:      s.claude.snapshot(),
		Codex:       s.codex.snapshot(),
		OpenCode:    s.openCode.snapshot(),
		Antigravity: s.antigravity.snapshot(),
		Muse:        s.muse.snapshot(),
		Kiro:        s.kiro.snapshot(),
	}
}

func (s *Scanner) maybeSaveCacheLocked(loc *time.Location) {
	if s.cachePath == "" || !s.isDirtyLocked() || s.saving {
		return
	}
	if !s.lastSave.IsZero() && time.Since(s.lastSave) < usageCacheSaveInterval {
		return
	}
	snap := s.snapshotCacheLocked(loc)
	s.clearDirtyLocked()
	s.saving = true
	s.lastSave = time.Now()
	path := s.cachePath
	go func() {
		err := writeDiskCache(path, snap)
		s.mu.Lock()
		s.saving = false
		if err != nil {
			// Allow a later summary to retry writing the cache.
			s.lastSave = time.Time{}
		}
		s.mu.Unlock()
	}()
}

// SaveCache writes the scanner's current in-memory state to its configured
// cache path synchronously. It is a no-op when WithCache was not configured.
func (s *Scanner) SaveCache() error {
	s.mu.Lock()
	if s.cachePath == "" {
		s.mu.Unlock()
		return nil
	}
	loc := s.claude.loc
	if loc == nil {
		loc = s.codex.loc
	}
	if loc == nil {
		loc = time.Local
	}
	snap := s.snapshotCacheLocked(loc)
	s.clearDirtyLocked()
	s.lastSave = time.Now()
	path := s.cachePath
	s.mu.Unlock()
	return writeDiskCache(path, snap)
}

func writeDiskCache(path string, snap *diskCache) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), "usage-cache-*.tmp")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	bw := bufio.NewWriterSize(tmp, 256<<10)
	if err := gob.NewEncoder(bw).Encode(snap); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := bw.Flush(); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	_ = os.Chmod(tmpName, 0o600)
	if err := os.Rename(tmpName, path); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	return nil
}

func (l *logs) snapshot() diskLogs {
	l.mu.Lock()
	defer l.mu.Unlock()
	out := diskLogs{
		Files: make([]diskFileState, 0, len(l.files)),
	}
	labelIndex := map[*label]int32{}
	indexOf := func(lb *label) int32 {
		if lb == nil {
			return -1
		}
		if idx, ok := labelIndex[lb]; ok {
			return idx
		}
		idx := int32(len(out.Labels))
		labelIndex[lb] = idx
		out.Labels = append(out.Labels, diskLabel{
			Agent: lb.agent, Provider: lb.provider, Model: lb.model, Session: lb.session, Limit: lb.limit,
		})
		return idx
	}
	packSpends := func(src []spend) []diskSpend {
		if len(src) == 0 {
			return nil
		}
		dst := make([]diskSpend, len(src))
		for i, sp := range src {
			var flags uint8
			if sp.long {
				flags |= spendFlagLong
			}
			if sp.fast {
				flags |= spendFlagFast
			}
			if sp.advisor {
				flags |= spendFlagAdvisor
			}
			dst[i] = diskSpend{
				At: sp.at, Label: indexOf(sp.label), Key: sp.key, Tokens: sp.tokens,
				Write1h: sp.write1h, Credits: sp.credits, Flags: flags,
			}
		}
		return dst
	}
	for path, st := range l.files {
		var keys []diskWritten
		if len(st.keys) > 0 {
			keys = make([]diskWritten, len(st.keys))
			for i, w := range st.keys {
				keys[i] = diskWritten{Key: w.key, At: w.at, Output: w.output}
			}
		}
		out.Files = append(out.Files, diskFileState{
			Path:        path,
			Size:        st.size,
			ModUnixNano: st.mod.UnixNano(),
			Offset:      st.offset,
			Skipped:     st.skipped,
			First:       st.first,
			Slots:       packSpends(st.slots),
			Calls:       packSpends(st.calls),
			Keys:        keys,
			Total:       st.total,
			Counted:     st.counted,
			Model:       st.model,
		})
	}
	return out
}

func (l *logs) restore(dl diskLogs, loc *time.Location) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if len(dl.Files) == 0 {
		return
	}
	lbls := make([]*label, len(dl.Labels))
	made := make(map[label]*label, len(dl.Labels))
	for i, d := range dl.Labels {
		lb := &label{agent: d.Agent, provider: d.Provider, model: d.Model, session: d.Session, limit: d.Limit}
		lbls[i] = lb
		made[label{agent: d.Agent, provider: d.Provider, model: d.Model, session: d.Session}] = lb
	}
	unpackSpends := func(src []diskSpend) []spend {
		if len(src) == 0 {
			return nil
		}
		dst := make([]spend, len(src))
		for i, sp := range src {
			var lb *label
			if sp.Label >= 0 && int(sp.Label) < len(lbls) {
				lb = lbls[sp.Label]
			}
			dst[i] = spend{
				at: sp.At, label: lb, key: sp.Key, tokens: sp.Tokens,
				write1h: sp.Write1h, credits: sp.Credits,
				long:    sp.Flags&spendFlagLong != 0,
				fast:    sp.Flags&spendFlagFast != 0,
				advisor: sp.Flags&spendFlagAdvisor != 0,
			}
		}
		return dst
	}
	files := make(map[string]*fileState, len(dl.Files))
	keyCount := map[uint64]int{}
	shared := map[uint64]struct{}{}
	for _, df := range dl.Files {
		var keys []written
		if len(df.Keys) > 0 {
			keys = make([]written, len(df.Keys))
			for i, w := range df.Keys {
				keys[i] = written{key: w.Key, at: w.At, output: w.Output}
				keyCount[w.Key]++
				if keyCount[w.Key] == 2 {
					shared[w.Key] = struct{}{}
				}
			}
		}
		files[df.Path] = &fileState{
			size:    df.Size,
			mod:     time.Unix(0, df.ModUnixNano),
			offset:  df.Offset,
			skipped: df.Skipped,
			first:   df.First,
			slots:   unpackSpends(df.Slots),
			calls:   unpackSpends(df.Calls),
			keys:    keys,
			total:   df.Total,
			counted: df.Counted,
			model:   df.Model,
		}
	}
	l.files = files
	l.labels = &labels{made: made}
	l.loc = loc
	l.keyCount = keyCount
	l.shared = shared
	l.dirty = false
}

func (o *openCodeReader) snapshot() diskOpenCode {
	o.mu.Lock()
	defer o.mu.Unlock()
	recs := make([]Record, len(o.records))
	copy(recs, o.records)
	return diskOpenCode{Fingerprint: o.fingerprint, Records: recs, Skipped: o.skipped}
}

func (o *openCodeReader) restore(d diskOpenCode) {
	o.mu.Lock()
	defer o.mu.Unlock()
	if d.Fingerprint == "" {
		return
	}
	o.fingerprint = d.Fingerprint
	o.records = d.Records
	o.skipped = d.Skipped
	o.dirty = false
}

func (a *antigravityReader) snapshot() []diskAntigravityDB {
	a.mu.Lock()
	defer a.mu.Unlock()
	out := make([]diskAntigravityDB, 0, len(a.dbs))
	for path, db := range a.dbs {
		var calls []diskAntigravityCall
		if len(db.calls) > 0 {
			calls = make([]diskAntigravityCall, len(db.calls))
			for i, c := range db.calls {
				calls[i] = diskAntigravityCall{Record: c.record, Keys: c.keys, Timed: c.timed}
			}
		}
		out = append(out, diskAntigravityDB{Path: path, Fingerprint: db.fingerprint, Calls: calls, Err: db.err})
	}
	return out
}

func (a *antigravityReader) restore(dbs []diskAntigravityDB) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if len(dbs) == 0 {
		return
	}
	m := make(map[string]*antigravityDB, len(dbs))
	for _, d := range dbs {
		var calls []antigravityCall
		if len(d.Calls) > 0 {
			calls = make([]antigravityCall, len(d.Calls))
			for i, c := range d.Calls {
				calls[i] = antigravityCall{record: c.Record, keys: c.Keys, timed: c.Timed}
			}
		}
		// One saved as unreadable is read again: versions before this one
		// saved reads that were only cut off as failures.
		if d.Err {
			d.Fingerprint = ""
		}
		m[d.Path] = &antigravityDB{fingerprint: d.Fingerprint, calls: calls, err: d.Err}
	}
	a.dbs = m
	a.rev++
	a.cachedReady = false
	a.dirty = false
}

func (m *museReader) snapshot() []diskMuseLog {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]diskMuseLog, 0, len(m.logs))
	for path, lg := range m.logs {
		out = append(out, diskMuseLog{
			Path: path, Size: lg.size, ModUnixNano: lg.mod.UnixNano(),
			Records: lg.records, Bad: lg.bad, Helper: lg.helper,
		})
	}
	return out
}

func (m *museReader) restore(logs []diskMuseLog) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if len(logs) == 0 {
		return
	}
	mp := make(map[string]museLog, len(logs))
	for _, d := range logs {
		mp[d.Path] = museLog{
			size: d.Size, mod: time.Unix(0, d.ModUnixNano),
			records: d.Records, bad: d.Bad, helper: d.Helper,
		}
	}
	m.logs = mp
	m.dirty = false
}

func (k *kiroReader) snapshot() []diskKiroChat {
	k.mu.Lock()
	defer k.mu.Unlock()
	out := make([]diskKiroChat, 0, len(k.chats))
	for path, c := range k.chats {
		out = append(out, diskKiroChat{
			Path: path, Size: c.size, ModUnixNano: c.mod.UnixNano(),
			Records: c.records, Bad: c.bad,
		})
	}
	return out
}

func (k *kiroReader) restore(chats []diskKiroChat) {
	k.mu.Lock()
	defer k.mu.Unlock()
	if len(chats) == 0 {
		return
	}
	mp := make(map[string]kiroChat, len(chats))
	for _, d := range chats {
		mp[d.Path] = kiroChat{
			size: d.Size, mod: time.Unix(0, d.ModUnixNano),
			records: d.Records, bad: d.Bad,
		}
	}
	k.chats = mp
	k.dirty = false
}
