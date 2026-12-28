// Package usage reads what the agents on this Mac spent, from each agent's
// own records, and sums it up for a stretch of time: tokens by kind, and
// what the API would have charged for them.
package usage

import (
	"context"
	"database/sql"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Scanner reads the records, keeping what it read of each log so the next
// read only takes what was added.
type Scanner struct {
	// mu makes one summary at a time: the sums a read returns are the
	// logs' own, added to by the next read.
	mu     sync.Mutex
	home   string
	claude *logs
	codex  *logs
	prices *Prices
	// openCode reads OpenCode's database, cached by its file fingerprint.
	openCode   *openCodeReader
	openCodeDB string
	// antigravity reads agy's conversations, one database each, under
	// antigravityRoots.
	antigravity      *antigravityReader
	antigravityRoots []string
	// muse reads Muse's session logs under museRoot; kiro Kiro's chats in
	// kiroDir.
	muse     *museReader
	museRoot string
	kiro     *kiroReader
	kiroDir  string

	// cachePath, when set via WithCache, persists parsed per-file and per-DB
	// usage summaries across daemon restarts.
	cachePath   string
	cacheLoaded bool
	lastSave    time.Time
	saving      bool

	// keptPath, set by WithKept, is the file of what deleted conversations
	// cost, read when first needed.
	keptPath string
	keptOnce sync.Once
	kept     *keptUsage

	// historyPath, set by WithHistory, is the file of what was spent that
	// outlasts the agents' own records; historyErr is why it can't be used.
	historyPath string
	history     *history
	historyErr  error

	// flightMu coalesces concurrent Summary calls for the same range so
	// simultaneous requests from multiple views or devices share one scan.
	flightMu sync.Mutex
	flights  map[int]*summaryFlight
}

type summaryFlight struct {
	at   time.Time
	loc  *time.Location
	done chan struct{}
	out  protocol.Usage
}

// ScannerOption configures a Scanner.
type ScannerOption func(*Scanner)

// WithCache persists parsed usage state at path so daemon restarts avoid
// re-reading unchanged historical logs and SQLite databases.
func WithCache(path string) ScannerOption {
	return func(s *Scanner) { s.cachePath = path }
}

func NewScanner(home string, prices *Prices, options ...ScannerOption) *Scanner {
	data := os.Getenv("XDG_DATA_HOME")
	if data == "" {
		data = filepath.Join(home, ".local", "share")
	}
	s := &Scanner{
		home:             home,
		claude:           newLogs(isClaudeLog, parseClaude),
		codex:            newLogs(isCodexLog, parseCodex),
		prices:           prices,
		openCode:         newOpenCodeReader(),
		openCodeDB:       filepath.Join(data, "opencode", "opencode.db"),
		antigravity:      newAntigravityReader(),
		antigravityRoots: antigravityRoots(home),
		muse:             newMuseReader(),
		museRoot:         filepath.Join(data, "muse", "sessions"),
		kiro:             newKiroReader(),
		kiroDir:          filepath.Join(home, ".kiro", "sessions", "cli"),
	}
	for _, option := range options {
		option(s)
	}
	return s
}

// antigravityRoots are where agy and its IDE keep their conversations, or
// the folders ANTIGRAVITY_DATA_DIR names, comma-separated.
func antigravityRoots(home string) []string {
	roots := []string{
		filepath.Join(home, ".gemini", "antigravity"), filepath.Join(home, ".gemini", "antigravity-cli"),
		filepath.Join(home, ".gemini", "antigravity-ide"), filepath.Join(home, ".gemini", "antigravity-backup"),
		filepath.Join(home, ".config", "antigravity"),
	}
	if set := os.Getenv("ANTIGRAVITY_DATA_DIR"); strings.TrimSpace(set) != "" {
		roots = nil
		for _, root := range strings.Split(set, ",") {
			if root = strings.TrimSpace(root); root != "" {
				roots = append(roots, root)
			}
		}
	}
	// One folder linked under two names is read once.
	seen := map[string]bool{}
	var out []string
	for _, root := range roots {
		if real, err := filepath.EvalSymlinks(root); err == nil {
			root = real
		}
		if !seen[root] {
			seen[root] = true
			out = append(out, root)
		}
	}
	return out
}

// read reads every agent's calls since since in parallel: what they add up
// to, when the earliest was made, and how many records couldn't be read. Slots
// are cut for loc's clock.
func (s *Scanner) read(ctx context.Context, since time.Time, catalog Catalog, loc *time.Location) ([][]spend, time.Time, int) {
	// A log changed in the range may hold calls from before it; they are
	// left out when summed.
	var (
		claudeSums    [][]spend
		claudeFirst   int64
		claudeSkipped int

		codexSums    [][]spend
		codexFirst   int64
		codexSkipped int

		opencode        []Record
		skippedOpenCode int

		antigravity        []Record
		skippedAntigravity int

		muse        []Record
		skippedMuse int

		kiro        []Record
		skippedKiro int

		wg sync.WaitGroup
	)
	wg.Add(6)
	go func() {
		defer wg.Done()
		claudeSums, claudeFirst, claudeSkipped = s.claude.read(filepath.Join(s.home, ".claude", "projects"), since, catalog, loc)
	}()
	go func() {
		defer wg.Done()
		codexHome := filepath.Join(s.home, ".codex")
		codexSums, codexFirst, codexSkipped = s.codex.readRoots(
			[]string{filepath.Join(codexHome, "sessions"), filepath.Join(codexHome, "archived_sessions")},
			since, catalog, loc,
		)
	}()
	go func() {
		defer wg.Done()
		opencode, skippedOpenCode = s.openCode.read(ctx, s.openCodeDB, since)
	}()
	go func() {
		defer wg.Done()
		s.keptUsage()
		antigravity, skippedAntigravity = s.antigravity.read(ctx, s.antigravityRoots, since)
	}()
	go func() {
		defer wg.Done()
		muse, skippedMuse = s.muse.read(s.museRoot, since)
	}()
	go func() {
		defer wg.Done()
		kiro, skippedKiro = s.kiro.read(s.kiroDir, since)
	}()
	wg.Wait()

	sums := make([][]spend, 0, len(claudeSums)+len(codexSums)+1)
	sums = append(sums, claudeSums...)
	sums = append(sums, codexSums...)

	first := claudeFirst
	if codexFirst != 0 && (first == 0 || codexFirst < first) {
		first = codexFirst
	}
	others := spends(slices.Concat(opencode, antigravity, muse, kiro), catalog)
	for _, c := range others {
		if first == 0 || c.at < first {
			first = c.at
		}
	}
	earliest := time.Time{}
	if first != 0 {
		earliest = time.Unix(0, first)
	}
	skipped := claudeSkipped + codexSkipped + skippedOpenCode + skippedAntigravity + skippedMuse + skippedKiro
	return append(sums, others), earliest, skipped
}

// Summary sums the last days days, or everything the records hold for 0.
func (s *Scanner) Summary(ctx context.Context, days int, now time.Time) protocol.Usage {
	s.flightMu.Lock()
	if f := s.flights[days]; f != nil && f.loc == now.Location() && now.Sub(f.at).Abs() < 5*time.Second {
		s.flightMu.Unlock()
		select {
		case <-f.done:
			return f.out
		case <-ctx.Done():
			return protocol.Usage{Days: days}
		}
	}
	flight := &summaryFlight{at: now, loc: now.Location(), done: make(chan struct{})}
	if s.flights == nil {
		s.flights = map[int]*summaryFlight{}
	}
	s.flights[days] = flight
	s.flightMu.Unlock()

	// Read to the end though whoever asked leaves: others may be waiting on
	// the same answer, and what is read is kept for the next to ask.
	out := s.computeSummary(context.WithoutCancel(ctx), days, now)

	s.flightMu.Lock()
	flight.out = out
	if s.flights[days] == flight {
		delete(s.flights, days)
	}
	close(flight.done)
	s.flightMu.Unlock()
	return out
}

func (s *Scanner) computeSummary(ctx context.Context, days int, now time.Time) protocol.Usage {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadCacheLocked(now.Location())
	catalog := s.prices.Catalog(ctx)
	history := s.openHistoryLocked()
	var out protocol.Usage
	if days == 0 {
		sums, earliest, skipped := s.read(ctx, time.Time{}, catalog, now.Location())
		calls := onceEach(sums)
		if history != nil {
			s.historyErr = history.keep(calls)
			if kept := history.first(); kept != 0 && (earliest.IsZero() || kept < earliest.UnixNano()) {
				earliest = time.Unix(0, kept)
			}
		}
		first := now
		if !earliest.IsZero() && earliest.Before(first) {
			first = earliest
		}
		from, unit := AllTime(first, now)
		out = summarizeWith(history, calls, catalog, days, from, unit, now, skipped)
	} else {
		from, unit := Window(days, now)
		sums, _, skipped := s.read(ctx, from, catalog, now.Location())
		out = summarizeWith(history, onceEach(sums), catalog, days, from, unit, now, skipped)
	}
	s.maybeSaveCacheLocked(now.Location())
	return out
}

// summarizeWith sums the calls from from to now, and what the history holds
// that they no longer do.
func summarizeWith(h *history, calls []spend, catalog Catalog, days int, from time.Time, unit Unit, now time.Time, skipped int) protocol.Usage {
	if h == nil {
		return summarize(calls, nil, catalog, days, from, unit, now, skipped)
	}
	calls, sessions, back, out := h.fill(calls, from, now)
	u := summarize(calls, sessions, catalog, days, from, unit, now, skipped)
	if len(back) > 0 {
		// Of the calls taken out, only those in the range were counted.
		in := summarize(back, nil, catalog, days, from, unit, now, 0)
		had := summarize(out, nil, catalog, days, from, unit, now, 0)
		u.Kept = &protocol.UsagePart{
			Tokens: protocol.Tokens{
				Input: in.Tokens.Input - had.Tokens.Input, CacheRead: in.Tokens.CacheRead - had.Tokens.CacheRead,
				CacheWrite: in.Tokens.CacheWrite - had.Tokens.CacheWrite, Output: in.Tokens.Output - had.Tokens.Output,
			},
			Cost: in.Cost.Total() - had.Cost.Total(),
		}
	}
	return u
}

// Unit is how wide a range's buckets are.
type Unit string

const (
	Hour  Unit = "hour"
	Day   Unit = "day"
	Week  Unit = "week"
	Month Unit = "month"
)

// Window is where a range of days begins, and how wide its buckets are:
// the last day by the hour, up to six months by local day from the
// midnight that makes days days with today, a year by week.
func Window(days int, now time.Time) (time.Time, Unit) {
	y, m, d := now.Date()
	switch {
	case days <= 1:
		return now.Truncate(time.Hour).Add(-23 * time.Hour), Hour
	case days <= 180:
		return time.Date(y, m, d-(days-1), 0, 0, 0, 0, now.Location()), Day
	default:
		return startOf(time.Date(y, m, d-(days-1), 0, 0, 0, 0, now.Location()), Week), Week
	}
}

// AllTime is where everything begins, from the first record: by week, or
// by month past two years.
func AllTime(first, now time.Time) (time.Time, Unit) {
	first = first.In(now.Location())
	if now.Sub(first) > 2*365*24*time.Hour {
		return startOf(first, Month), Month
	}
	return startOf(first, Week), Week
}

// startOf is the local start of the week (Monday) or month holding t.
func startOf(t time.Time, unit Unit) time.Time {
	y, m, d := t.Date()
	if unit == Month {
		return time.Date(y, m, 1, 0, 0, 0, 0, t.Location())
	}
	monday := (int(t.Weekday()) + 6) % 7
	return time.Date(y, m, d-monday, 0, 0, 0, 0, t.Location())
}

// next is the start of the bucket after the one starting at t. Days, weeks
// and months go by the calendar: a day can be 23 or 25 hours long.
func next(t time.Time, unit Unit) time.Time {
	y, m, d := t.Date()
	switch unit {
	case Hour:
		return t.Add(time.Hour)
	case Week:
		return time.Date(y, m, d+7, 0, 0, 0, 0, t.Location())
	case Month:
		return time.Date(y, m+1, 1, 0, 0, 0, 0, t.Location())
	default:
		return time.Date(y, m, d+1, 0, 0, 0, 0, t.Location())
	}
}

// openCodeReader caches OpenCode's assistant messages in memory keyed by the
// database's file/WAL fingerprint so repeated usage queries filter in-memory
// instead of rescanning opencode.db.
type openCodeReader struct {
	mu          sync.Mutex
	fingerprint string
	records     []Record
	skipped     int
	dirty       bool
}

func newOpenCodeReader() *openCodeReader { return &openCodeReader{} }

func (o *openCodeReader) read(ctx context.Context, dbPath string, since time.Time) ([]Record, int) {
	o.mu.Lock()
	defer o.mu.Unlock()
	info, err := os.Stat(dbPath)
	if err != nil {
		if o.fingerprint != "" {
			o.fingerprint, o.records, o.skipped = "", nil, 0
			o.dirty = true
		}
		return nil, 0
	}
	fp, _ := dbFingerprint(dbPath, info)
	if fp != o.fingerprint {
		records, skipped := readOpenCode(ctx, dbPath, time.Time{})
		o.fingerprint, o.records, o.skipped = fp, records, skipped
		o.dirty = true
	}
	if since.IsZero() {
		return o.records, o.skipped
	}
	out := make([]Record, 0, len(o.records))
	for _, r := range o.records {
		if !r.At.Before(since) {
			out = append(out, r)
		}
	}
	return out, o.skipped
}

// readOpenCode reads OpenCode's assistant messages directly from its SQLite
// database in-process, read-only.
func readOpenCode(ctx context.Context, dbPath string, since time.Time) ([]Record, int) {
	if _, err := os.Stat(dbPath); err != nil {
		return nil, 0
	}
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	db, err := openReadOnlySQLite(dbPath)
	if err != nil {
		return nil, 1
	}
	defer db.Close()

	tableRows, err := db.QueryContext(ctx,
		`select name from sqlite_master where type = 'table' and name in ('message', 'session_message')`)
	if err != nil {
		return nil, 1
	}
	has := map[string]bool{}
	for tableRows.Next() {
		var name string
		if err := tableRows.Scan(&name); err != nil {
			tableRows.Close()
			return nil, 1
		}
		has[name] = true
	}
	if err := tableRows.Err(); err != nil {
		tableRows.Close()
		return nil, 1
	}
	tableRows.Close()

	after := strconv.FormatInt(since.UnixMilli(), 10)
	// OpenCode 2 keeps a session's messages in session_message, and copied
	// the ones from before into it under the same ids; OpenCode 1 kept them
	// in message. A reply in both is read from session_message.
	var parts []string
	if has["session_message"] {
		parts = append(parts, `select session_id, time_created, coalesce(json_extract(data,'$.model.id'),''), coalesce(json_extract(data,'$.model.providerID'),''),`+
			` coalesce(json_extract(data,'$.tokens.input'),0), coalesce(json_extract(data,'$.tokens.output'),0), coalesce(json_extract(data,'$.tokens.reasoning'),0),`+
			` coalesce(json_extract(data,'$.tokens.cache.read'),0), coalesce(json_extract(data,'$.tokens.cache.write'),0)`+
			` from session_message where type = 'assistant' and time_created >= `+after)
	}
	if has["message"] {
		old := `select session_id, time_created, coalesce(json_extract(data,'$.modelID'),''), coalesce(json_extract(data,'$.providerID'),''),` +
			` coalesce(json_extract(data,'$.tokens.input'),0), coalesce(json_extract(data,'$.tokens.output'),0), coalesce(json_extract(data,'$.tokens.reasoning'),0),` +
			` coalesce(json_extract(data,'$.tokens.cache.read'),0), coalesce(json_extract(data,'$.tokens.cache.write'),0)` +
			` from message where time_created >= ` + after + ` and json_extract(data,'$.role') = 'assistant'`
		if has["session_message"] {
			old += ` and id not in (select id from session_message)`
		}
		parts = append(parts, old)
	}
	if len(parts) == 0 {
		return nil, 0
	}
	rows, err := db.QueryContext(ctx, strings.Join(parts, " union all "))
	if err != nil {
		return nil, 0
	}
	defer rows.Close()
	var records []Record
	for rows.Next() {
		var (
			session, model, provider sql.NullString
			at                       int64
			in, out, reason, rd, wr  float64
		)
		if err := rows.Scan(&session, &at, &model, &provider, &in, &out, &reason, &rd, &wr); err != nil {
			return nil, 1
		}
		tokens := protocol.Tokens{Input: int64(in), CacheRead: int64(rd), CacheWrite: int64(wr), Output: int64(out + reason)}
		if tokens.Total() == 0 {
			continue
		}
		records = append(records, Record{
			Agent: protocol.KindOpenCode, Session: session.String, Model: model.String, Provider: provider.String,
			At: time.UnixMilli(at), Tokens: tokens, Context: tokens.Input + tokens.CacheRead + tokens.CacheWrite,
		})
	}
	if err := rows.Err(); err != nil {
		return nil, 1
	}
	return records, 0
}

// Cost is what the API would charge for a call at these prices.
func Cost(r Record, p Price) protocol.UsageCost {
	return cost(r.Tokens, r.CacheWrite1h, p.Above != nil && r.Context > p.AboveTokens, p)
}

// cost is what the API would charge for tokens, past the prompt length
// prices rise at when long.
func cost(tokens protocol.Tokens, write1h int64, long bool, p Price) protocol.UsageCost {
	if long && p.Above != nil {
		p = *p.Above
	}
	writes5m := tokens.CacheWrite - write1h
	return protocol.UsageCost{
		Input:      float64(tokens.Input) * p.Input / 1e6,
		CacheRead:  float64(tokens.CacheRead) * p.CacheRead / 1e6,
		CacheWrite: (float64(writes5m)*p.CacheWrite + float64(write1h)*p.Input*2) / 1e6,
		Output:     float64(tokens.Output) * p.Output / 1e6,
	}
}

// Summarize sums the records from from to now in buckets a unit wide.
func Summarize(records []Record, catalog Catalog, days int, from time.Time, unit Unit, now time.Time, skipped int) protocol.Usage {
	return summarize(onceEach([][]spend{spends(records, catalog)}), nil, catalog, days, from, unit, now, skipped)
}

// onceEach is every sum and call in one list. A call more than one log holds
// is in it once, where it is first found, with the largest counts any of them
// holds: one may hold only a reply's first lines, written before its output
// was all counted.
func onceEach(sums [][]spend) []spend {
	n := 0
	largest := map[uint64]spend{}
	for _, part := range sums {
		n += len(part)
		for _, s := range part {
			if s.key == 0 {
				continue
			}
			if most, ok := largest[s.key]; ok {
				most.grow(s)
				largest[s.key] = most
			} else {
				largest[s.key] = s
			}
		}
	}
	out := make([]spend, 0, n)
	counted := map[uint64]bool{}
	for _, part := range sums {
		for _, s := range part {
			if s.key != 0 {
				if counted[s.key] {
					continue
				}
				counted[s.key] = true
				most := largest[s.key]
				s.tokens, s.write1h, s.long, s.fast, s.credits = most.tokens, most.write1h, most.long, most.fast, most.credits
			}
			out = append(out, s)
		}
	}
	return out
}

// summarize sums what was spent from from to now in buckets a unit wide.
// also are sessions of that time known from elsewhere, counted with those of
// the calls.
func summarize(calls []spend, also map[sessionKey]bool, catalog Catalog, days int, from time.Time, unit Unit, now time.Time, skipped int) protocol.Usage {
	u := protocol.Usage{Days: days, Hourly: unit == Hour, Unit: string(unit), Skipped: skipped}
	var starts []int64
	for t := from; !t.After(now); t = next(t, unit) {
		starts = append(starts, t.UnixNano())
	}
	u.Buckets = make([]protocol.UsageBucket, len(starts))
	for i, start := range starts {
		u.Buckets[i] = protocol.UsageBucket{Start: start / 1e6, Cost: map[protocol.Kind]float64{}, Tokens: map[protocol.Kind]int64{}}
	}
	bucket := func(at int64) int {
		i := sort.Search(len(starts), func(i int) bool { return starts[i] > at }) - 1
		return i
	}

	type modelKey struct {
		kind  protocol.Kind
		model string
	}
	type priced struct {
		Price
		ok bool
	}
	type priceKey struct {
		label *label
		fast  bool
	}
	agents := map[protocol.Kind]*protocol.AgentUsage{}
	models := map[modelKey]*protocol.ModelUsage{}
	sessions := map[sessionKey]bool{}
	prices := map[priceKey]priced{}
	start, end := from.UnixNano(), now.UnixNano()
	for _, s := range calls {
		if s.at < start || s.at > end {
			continue
		}
		l := s.label
		price, found := prices[priceKey{l, s.fast}]
		if !found {
			price.Price, price.ok = catalog.Lookup(l.provider, l.model)
			if s.fast {
				price.Price = price.fast(l.model)
			}
			prices[priceKey{l, s.fast}] = price
		}
		var spent protocol.UsageCost
		if price.ok {
			spent = cost(s.tokens, s.write1h, s.long, price.Price)
			u.CacheSavings += float64(s.tokens.CacheRead) * (price.Input - price.CacheRead) / 1e6
		}
		a := agents[l.agent]
		if a == nil {
			a = &protocol.AgentUsage{Kind: l.agent}
			agents[l.agent] = a
		}
		a.Tokens = a.Tokens.Add(s.tokens)
		a.Cost += spent.Total()
		a.Credits += s.credits
		// What the history put back names no session: its own are in also.
		if l.session != "" || also == nil {
			sessions[sessionKey{l.agent, l.session}] = true
		}

		key := modelKey{l.agent, l.model}
		m := models[key]
		if m == nil {
			m = &protocol.ModelUsage{Model: l.model, Kind: l.agent, Priced: price.ok}
			models[key] = m
		}
		m.Tokens = m.Tokens.Add(s.tokens)
		m.Cost += spent.Total()
		m.Credits += s.credits
		if part := modePart(m, s); part != nil {
			part.Tokens = part.Tokens.Add(s.tokens)
			part.Cost += spent.Total()
		}

		u.Tokens = u.Tokens.Add(s.tokens)
		u.Credits += s.credits
		u.Cost.Input += spent.Input
		u.Cost.CacheRead += spent.CacheRead
		u.Cost.CacheWrite += spent.CacheWrite
		u.Cost.Output += spent.Output

		if i := bucket(s.at); i >= 0 {
			u.Buckets[i].Cost[l.agent] += spent.Total()
			u.Buckets[i].Tokens[l.agent] += s.tokens.Total()
			if s.credits > 0 {
				if u.Buckets[i].Credits == nil {
					u.Buckets[i].Credits = map[protocol.Kind]float64{}
				}
				u.Buckets[i].Credits[l.agent] += s.credits
			}
		}
	}
	for session := range also {
		if agents[session.kind] != nil {
			sessions[session] = true
		}
	}
	for session := range sessions {
		agents[session.kind].Sessions++
	}
	for _, a := range agents {
		u.Agents = append(u.Agents, *a)
	}
	sort.Slice(u.Agents, func(i, j int) bool {
		if u.Agents[i].Cost != u.Agents[j].Cost {
			return u.Agents[i].Cost > u.Agents[j].Cost
		}
		return u.Agents[i].Tokens.Total() > u.Agents[j].Tokens.Total()
	})
	for _, m := range models {
		u.Models = append(u.Models, *m)
	}
	sort.Slice(u.Models, func(i, j int) bool {
		if u.Models[i].Cost != u.Models[j].Cost {
			return u.Models[i].Cost > u.Models[j].Cost
		}
		return u.Models[i].Tokens.Total() > u.Models[j].Tokens.Total()
	})
	u.Sessions = len(sessions)
	return u
}

// modePart is the part of a model's share calls run fast or advising add
// to, made when first needed: nil for calls made the usual way.
func modePart(m *protocol.ModelUsage, s spend) *protocol.UsagePart {
	var part **protocol.UsagePart
	switch {
	case s.fast:
		part = &m.Fast
	case s.advisor:
		part = &m.Advisor
	default:
		return nil
	}
	if *part == nil {
		*part = &protocol.UsagePart{}
	}
	return *part
}
