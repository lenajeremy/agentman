package usage

import (
	"bytes"
	"context"
	"errors"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Antigravity (agy) keeps each conversation in its own SQLite database. A
// model call's tokens sit in protobuf blobs: once in gen_metadata (a call's
// generation) and again in steps (the step it served), so the two are
// matched by the ids the usage carries and counted once. The layout is
// T3 Code's reading of it, checked against agy's own databases.

const antigravityQueryTimeout = 20 * time.Second

// antigravityDB is what was read from one database, kept until it changes.
// One that couldn't be read has no fingerprint, so the next read tries it
// again, and keeps the calls read from it before.
type antigravityDB struct {
	fingerprint string
	calls       []antigravityCall
	err         bool
}

// antigravityCall is one usage found in a database, before it is matched
// with its copies.
type antigravityCall struct {
	record Record
	keys   []string
	// timed is how sure the time is: 2 the call's own, 1 the
	// conversation's, 0 the file's.
	timed int
}

// antigravitySkipDirs are large subdirectories under agy's data roots that
// never hold conversation .db files (artifacts, logs, presence, skills, etc.).
// Skipping them avoids walking tens of thousands of unrelated entries on every
// usage read while still finding .db files at the root, under conversations/,
// or in any other custom subfolder.
var antigravitySkipDirs = map[string]bool{
	"annotations":          true,
	"bin":                  true,
	"brain":                true,
	"browser_recordings":   true,
	"builtin":              true,
	"cache":                true,
	"code_tracker":         true,
	"context_state":        true,
	"crashes":              true,
	"daemon":               true,
	"html_artifacts":       true,
	"implicit":             true,
	"knowledge":            true,
	"lib":                  true,
	"log":                  true,
	"mcp":                  true,
	"persistent_terminals": true,
	"plugin_cli_shims":     true,
	"plugin_data":          true,
	"plugins":              true,
	"presence":             true,
	"scratch":              true,
	"sidecar_data":         true,
	"skills":               true,
	"updater":              true,
}

type antigravityReader struct {
	mu  sync.Mutex
	dbs map[string]*antigravityDB
	// rev bumps whenever any cached database is added, updated, or removed.
	rev           uint64
	dirty         bool
	cachedReady   bool
	cachedRev     uint64
	cachedSince   time.Time
	cachedRecords []Record
	cachedSkipped int
	// kept are the calls of conversations kept before they were deleted, by
	// the path each had; counted while that path is gone.
	kept           map[string][]antigravityCall
	cachedKeptGone int
	// gone are databases read as if deleted, for tests on real records.
	gone map[string]bool
}

// addKept takes the calls of conversations kept.
func (a *antigravityReader) addKept(kept map[string][]antigravityCall) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.kept == nil {
		a.kept = map[string][]antigravityCall{}
	}
	for path, calls := range kept {
		a.kept[path] = calls
	}
	a.rev++
}

func newAntigravityReader() *antigravityReader {
	return &antigravityReader{dbs: map[string]*antigravityDB{}}
}

// read returns the calls made since since in every conversation under the
// roots, each counted once, and how many databases couldn't be read.
func (a *antigravityReader) read(ctx context.Context, roots []string, since time.Time) ([]Record, int) {
	a.mu.Lock()
	defer a.mu.Unlock()
	type job struct {
		path        string
		fingerprint string
		modified    time.Time
		calls       []antigravityCall
		bad         bool
		err         error
	}
	present := map[string]bool{}
	var inRange []string
	var jobs []*job
	for _, root := range roots {
		_ = filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			if entry.IsDir() {
				if path != root && antigravitySkipDirs[entry.Name()] {
					return filepath.SkipDir
				}
				return nil
			}
			if !strings.HasSuffix(path, ".db") || present[path] || a.gone[path] {
				return nil
			}
			info, err := entry.Info()
			if err != nil {
				return nil
			}
			present[path] = true
			fingerprint, changed := dbFingerprint(path, info)
			if changed.Before(since) {
				return nil
			}
			inRange = append(inRange, path)
			db := a.dbs[path]
			if db == nil || db.fingerprint != fingerprint {
				jobs = append(jobs, &job{path: path, fingerprint: fingerprint, modified: info.ModTime()})
			}
			return nil
		})
	}
	mutated := false
	if len(jobs) > 0 {
		workers := min(runtime.NumCPU(), 8, len(jobs))
		work := make(chan *job)
		var wg sync.WaitGroup
		for range workers {
			wg.Add(1)
			go func() {
				defer wg.Done()
				for j := range work {
					j.calls, j.bad, j.err = readAntigravityDB(ctx, j.path, j.modified)
				}
			}()
		}
		for _, j := range jobs {
			work <- j
		}
		close(work)
		wg.Wait()
		for _, j := range jobs {
			if j.err == nil {
				a.dbs[j.path] = &antigravityDB{fingerprint: j.fingerprint, calls: j.calls, err: j.bad}
				mutated = true
				continue
			}
			db := a.dbs[j.path]
			if db == nil {
				db = &antigravityDB{}
				a.dbs[j.path] = db
			}
			// Failing again as it did before is nothing new to save.
			mutated = mutated || !db.err
			db.fingerprint, db.err = "", true
		}
	}
	// Databases gone are let go; those only past the range are kept.
	for path := range a.dbs {
		if !present[path] {
			delete(a.dbs, path)
			mutated = true
		}
	}
	if mutated {
		a.rev++
		a.dirty = true
	}
	// A kept conversation counts once it is gone, and its copy on disk
	// until then.
	keptGone := 0
	for path := range a.kept {
		if !present[path] {
			keptGone++
		}
	}
	if a.cachedReady && a.cachedRev == a.rev && a.cachedSince.Equal(since) && a.cachedKeptGone == keptGone {
		return a.cachedRecords, a.cachedSkipped
	}
	var calls []antigravityCall
	for _, path := range slices.Sorted(maps.Keys(a.kept)) {
		if !present[path] {
			calls = append(calls, a.kept[path]...)
		}
	}
	skipped := 0
	for _, path := range inRange {
		db := a.dbs[path]
		if db == nil {
			continue
		}
		if db.err {
			skipped++
		}
		calls = append(calls, db.calls...)
	}
	var out []Record
	for _, r := range mergeAntigravity(calls) {
		if !r.At.Before(since) {
			out = append(out, r)
		}
	}
	a.cachedReady = true
	a.cachedRev = a.rev
	a.cachedSince = since
	a.cachedRecords = out
	a.cachedSkipped = skipped
	a.cachedKeptGone = keptGone
	return out, skipped
}

// dbFingerprint names a database's state, its write-ahead log's included:
// new rows land in the log first.
func dbFingerprint(path string, info fs.FileInfo) (string, time.Time) {
	changed := info.ModTime()
	fingerprint := info.ModTime().String() + "/" + strconv.FormatInt(info.Size(), 10)
	if wal, err := os.Stat(path + "-wal"); err == nil {
		fingerprint += "/" + wal.ModTime().String() + "/" + strconv.FormatInt(wal.Size(), 10)
		if wal.ModTime().After(changed) {
			changed = wal.ModTime()
		}
	}
	return fingerprint, changed
}

// readAntigravityDB reads one conversation's usage, and whether some of it
// made no sense. A database that isn't a conversation's is passed over. An
// error is a read that didn't happen, as when it was cut off or the database
// was busy: it says nothing about what the database holds.
func readAntigravityDB(ctx context.Context, path string, modified time.Time) (calls []antigravityCall, bad bool, err error) {
	ctx, cancel := context.WithTimeout(ctx, antigravityQueryTimeout)
	defer cancel()
	db, err := openReadOnlySQLite(path)
	if err != nil {
		return nil, false, err
	}
	defer db.Close()

	tableRows, err := db.QueryContext(ctx,
		`select name from sqlite_master where type = 'table' and name in ('gen_metadata', 'steps', 'trajectory_metadata_blob')`)
	if err != nil {
		return nil, false, err
	}
	has := map[string]bool{}
	for tableRows.Next() {
		var name string
		if err := tableRows.Scan(&name); err != nil {
			tableRows.Close()
			return nil, false, err
		}
		has[name] = true
	}
	if err := tableRows.Err(); err != nil {
		tableRows.Close()
		return nil, false, err
	}
	tableRows.Close()
	if !has["gen_metadata"] && !has["steps"] {
		return nil, false, nil
	}
	var parts []string
	if has["gen_metadata"] {
		parts = append(parts, `select 'g', idx, data from gen_metadata where data is not null`)
	}
	if has["steps"] {
		parts = append(parts, `select 's', idx, metadata from steps where metadata is not null`)
	}
	if has["trajectory_metadata_blob"] {
		parts = append(parts, `select 't', 0, data from trajectory_metadata_blob where data is not null`)
	}
	rows, err := db.QueryContext(ctx, strings.Join(parts, " union all "))
	if err != nil {
		return nil, false, err
	}
	defer rows.Close()
	session := strings.TrimSuffix(filepath.Base(path), ".db")
	var conversationAt time.Time
	type entry struct {
		idx  int64
		meta antigravityMeta
	}
	var generations, steps []entry
	for rows.Next() {
		var kind string
		var idx int64
		var raw []byte
		if err := rows.Scan(&kind, &idx, &raw); err != nil {
			bad = true
			continue
		}
		blob := bytes.Clone(raw)
		switch kind {
		case "t":
			if conversationAt.IsZero() {
				if fields, err := protoFields(blob); err == nil {
					conversationAt = protoTime(fields.nested(2))
				}
			}
		case "g", "s":
			meta, err := antigravityMetadata(blob, kind == "s")
			if err != nil {
				bad = true
				continue
			}
			if kind == "g" {
				generations = append(generations, entry{idx, meta})
			} else {
				steps = append(steps, entry{idx, meta})
			}
		}
	}
	if err := rows.Err(); err != nil {
		return nil, false, err
	}
	models := map[int64]string{}
	for _, g := range generations {
		models[g.idx] = g.meta.model
	}
	for _, source := range []struct {
		step    bool
		entries []entry
	}{{true, steps}, {false, generations}} {
		for _, e := range source.entries {
			for _, u := range e.meta.usages {
				output := max(u.number(3), u.number(9)+u.number(10))
				tokens := protocol.Tokens{Input: u.number(2), CacheRead: u.number(5), CacheWrite: u.number(4), Output: output}
				if tokens.Total() == 0 {
					continue
				}
				model := antigravityModelIDs[u.number(1)]
				if model == "" {
					model = e.meta.model
				}
				if model == "" && source.step {
					model = models[e.idx]
				}
				if model == "" {
					model = antigravityModel("", u.number(1))
				}
				call := antigravityCall{timed: 2}
				at := e.meta.at
				if at.IsZero() {
					at, call.timed = conversationAt, 1
				}
				if at.IsZero() {
					at, call.timed = modified, 0
				}
				for _, key := range []int{11, 12, 7} {
					if id := u.text(key); id != "" {
						call.keys = append(call.keys, strconv.Itoa(key)+":"+id)
					}
				}
				call.record = Record{
					Agent: protocol.KindAntigravity, Session: session, Model: model, Provider: antigravityProvider(model), At: at,
					Tokens: tokens, Context: tokens.Input + tokens.CacheRead + tokens.CacheWrite,
				}
				calls = append(calls, call)
			}
		}
	}
	return mergeAntigravityCalls(calls), bad, nil
}

// mergeAntigravityCalls collapses calls that share an id into one call while
// preserving the union of their ids so a subsequent cross-database merge sees
// the exact same equivalence classes.
func mergeAntigravityCalls(calls []antigravityCall) []antigravityCall {
	if len(calls) <= 1 {
		return calls
	}
	parent := make([]int, len(calls))
	for i := range parent {
		parent[i] = i
	}
	var find func(int) int
	find = func(i int) int {
		for parent[i] != i {
			parent[i] = parent[parent[i]]
			i = parent[i]
		}
		return i
	}
	owner := make(map[string]int, len(calls))
	for i, c := range calls {
		for _, key := range c.keys {
			if j, ok := owner[key]; ok {
				a, b := find(i), find(j)
				if a != b {
					parent[max(a, b)] = min(a, b)
				}
			} else {
				owner[key] = i
			}
		}
	}
	merged := make(map[int]*antigravityCall, len(calls))
	order := make([]int, 0, len(calls))
	for i := range calls {
		root := find(i)
		m := merged[root]
		if m == nil {
			c := calls[i]
			if len(c.keys) > 0 {
				c.keys = slices.Clone(c.keys)
			}
			merged[root] = &c
			order = append(order, root)
			continue
		}
		c := calls[i]
		t := &m.record.Tokens
		t.Input, t.CacheRead = max(t.Input, c.record.Tokens.Input), max(t.CacheRead, c.record.Tokens.CacheRead)
		t.CacheWrite, t.Output = max(t.CacheWrite, c.record.Tokens.CacheWrite), max(t.Output, c.record.Tokens.Output)
		m.record.Context = t.Input + t.CacheRead + t.CacheWrite
		if m.record.Model == "antigravity-unknown" {
			m.record.Model, m.record.Provider = c.record.Model, c.record.Provider
		}
		if c.timed > m.timed || c.timed == m.timed && c.record.At.Before(m.record.At) {
			m.record.At, m.timed = c.record.At, c.timed
		}
		for _, key := range c.keys {
			if !slices.Contains(m.keys, key) {
				m.keys = append(m.keys, key)
			}
		}
	}
	out := make([]antigravityCall, 0, len(order))
	for _, root := range order {
		out = append(out, *merged[root])
	}
	return out
}

// mergeAntigravity counts each call once: usages that share an id are one
// call, kept with the larger of each count and the surest time.
func mergeAntigravity(calls []antigravityCall) []Record {
	merged := mergeAntigravityCalls(calls)
	out := make([]Record, 0, len(merged))
	for _, m := range merged {
		out = append(out, m.record)
	}
	return out
}

// antigravityMeta is what a generation or a step says: its model, when it
// ran, and its usage, a retry's included.
type antigravityMeta struct {
	model  string
	at     time.Time
	usages []protoMessage
}

// antigravityMetadata reads a generation's blob (its message in field 1) or a
// step's.
func antigravityMetadata(blob []byte, step bool) (antigravityMeta, error) {
	root, err := protoFields(blob)
	if err != nil {
		return antigravityMeta{}, err
	}
	data := root
	if !step {
		if root.bytes(1) == nil {
			return antigravityMeta{}, errors.New("usage: antigravity generation without its message")
		}
		if data, err = protoFields(root.bytes(1)); err != nil {
			return antigravityMeta{}, err
		}
	}
	usageField, retryField, modelName, modelLabel, modelID := 4, 17, 19, 21, 3
	model := data
	if step {
		usageField, retryField, modelName, modelLabel, modelID = 9, 28, 12, 8, 1
		model = data.nested(24)
	}
	var meta antigravityMeta
	if u := data.bytes(usageField); u != nil {
		fields, err := protoFields(u)
		if err != nil {
			return antigravityMeta{}, err
		}
		meta.usages = append(meta.usages, fields)
	}
	for _, retry := range data[retryField] {
		if retry.bytes == nil {
			return antigravityMeta{}, errors.New("usage: antigravity retry isn't a message")
		}
		r, err := protoFields(retry.bytes)
		if err != nil {
			return antigravityMeta{}, err
		}
		if u := r.bytes(2); u != nil {
			fields, err := protoFields(u)
			if err != nil {
				return antigravityMeta{}, err
			}
			meta.usages = append(meta.usages, fields)
		}
	}
	name := model.text(modelName)
	if name == "" {
		name = model.text(modelLabel)
	}
	meta.model = antigravityModel(name, model.number(modelID))
	if step {
		if meta.at = protoTime(data.nested(8)); meta.at.IsZero() {
			meta.at = protoTime(data.nested(1))
		}
	} else {
		meta.at = protoTime(data.nested(9).nested(4))
	}
	return meta, nil
}

// antigravityModelIDs names the models agy knows by number alone.
var antigravityModelIDs = map[int64]string{
	246: "gemini-2.5-pro", 312: "gemini-2.5-flash", 313: "gemini-2.5-flash-thinking", 329: "gemini-2.5-flash-thinking",
	330: "gemini-2.5-flash-lite", 281: "claude-sonnet-4", 282: "claude-sonnet-4", 290: "claude-opus-4", 291: "claude-opus-4",
	333: "claude-sonnet-4-5", 334: "claude-sonnet-4-5", 340: "claude-haiku-4-5", 341: "claude-haiku-4-5",
	1026: "claude-opus-4-6", 1035: "claude-sonnet-4-6", 1016: "gemini-3.1-pro", 1036: "gemini-3.1-pro", 1037: "gemini-3.1-pro",
	1018: "gemini-3-flash-preview", 1084: "gemini-3-flash-preview", 1047: "gemini-3-flash-preview",
}

var (
	parenthesised = regexp.MustCompile(`\s*\([^)]*\)\s*$`)
	claudeVersion = regexp.MustCompile(`^claude-(4(?:\.\d+)?)-(sonnet|opus|haiku)`)
	effort        = regexp.MustCompile(`-(?:low|medium|high)$`)
)

// antigravityModel makes agy's display name a model id: "Claude Sonnet 4.6
// (Thinking)" is claude-sonnet-4-6, "Gemini 3.1 Pro (High)" gemini-3.1-pro.
func antigravityModel(name string, id int64) string {
	if name != "" {
		model := strings.ReplaceAll(parenthesised.ReplaceAllString(strings.ToLower(name), ""), " ", "-")
		if strings.HasPrefix(model, "claude-") {
			model = strings.ReplaceAll(claudeVersion.ReplaceAllString(model, "claude-$2-$1"), ".", "-")
		}
		return effort.ReplaceAllString(model, "")
	}
	if model, ok := antigravityModelIDs[id]; ok {
		return model
	}
	if id > 0 {
		return "antigravity-model-" + strconv.FormatInt(id, 10)
	}
	return "antigravity-unknown"
}

// antigravityProvider is whose prices a model of agy's goes by.
func antigravityProvider(model string) string {
	switch {
	case strings.HasPrefix(model, "claude-"):
		return "anthropic"
	case strings.HasPrefix(model, "gpt-"), strings.HasPrefix(model, "o3"), strings.HasPrefix(model, "o4"):
		return "openai"
	default:
		return "google"
	}
}

// A protobuf message read without its schema: each field number's values,
// a number or bytes.

type protoValue struct {
	number uint64
	bytes  []byte
}

type protoMessage map[int][]protoValue

func protoFields(b []byte) (protoMessage, error) {
	out := protoMessage{}
	for len(b) > 0 {
		tag, n := protoVarint(b)
		if n <= 0 {
			return nil, errors.New("usage: bad protobuf tag")
		}
		b = b[n:]
		field, wire := int(tag>>3), tag&7
		if field == 0 {
			return nil, errors.New("usage: bad protobuf field")
		}
		switch wire {
		case 0:
			v, n := protoVarint(b)
			if n <= 0 {
				return nil, errors.New("usage: bad protobuf varint")
			}
			b = b[n:]
			out[field] = append(out[field], protoValue{number: v})
		case 1, 5:
			size := 8
			if wire == 5 {
				size = 4
			}
			if len(b) < size {
				return nil, errors.New("usage: truncated protobuf field")
			}
			b = b[size:]
		case 2:
			size, n := protoVarint(b)
			if n <= 0 || size > uint64(len(b)-n) {
				return nil, errors.New("usage: truncated protobuf field")
			}
			b = b[n:]
			out[field] = append(out[field], protoValue{bytes: b[:size]})
			b = b[size:]
		default:
			return nil, errors.New("usage: unsupported protobuf wire type")
		}
	}
	return out, nil
}

func protoVarint(b []byte) (uint64, int) {
	var v uint64
	for i := 0; i < len(b) && i < 10; i++ {
		v |= uint64(b[i]&0x7f) << (7 * i)
		if b[i] < 0x80 {
			return v, i + 1
		}
	}
	return 0, -1
}

func (m protoMessage) number(field int) int64 {
	if values := m[field]; len(values) > 0 && values[0].bytes == nil {
		return int64(values[0].number)
	}
	return 0
}

func (m protoMessage) bytes(field int) []byte {
	if values := m[field]; len(values) > 0 {
		return values[0].bytes
	}
	return nil
}

func (m protoMessage) nested(field int) protoMessage {
	b := m.bytes(field)
	if b == nil {
		return protoMessage{}
	}
	fields, err := protoFields(b)
	if err != nil {
		return protoMessage{}
	}
	return fields
}

func (m protoMessage) text(field int) string {
	b := m.bytes(field)
	if b == nil || !utf8.Valid(b) {
		return ""
	}
	return strings.TrimSpace(string(b))
}

// protoTime reads a google.protobuf.Timestamp: seconds, then nanoseconds.
func protoTime(m protoMessage) time.Time {
	seconds := m.number(1)
	if seconds <= 0 {
		return time.Time{}
	}
	return time.Unix(seconds, m.number(2)).Round(time.Millisecond)
}
