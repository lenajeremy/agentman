package usage

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// The agents' own records don't last. Claude deletes a conversation nobody has
// gone back to for 30 days (cleanupPeriodDays in its settings), and people
// delete them too: what those cost would leave Usage with them. The history
// is what outlasts them. For each agent and each hour it keeps the fullest
// count ever read, and Usage takes whichever holds more of an hour, the
// records or the history.
//
// An hour is kept whole, not conversation by conversation. A call that several
// logs hold is counted in one of them, and in another once that one is
// deleted: kept by conversation, it would count twice. What that can't tell
// is a conversation deleted within the hour it ran in from one that spends
// after it in the same hour: the larger of the two is counted.
//
// Unlike the cache, the history is the only record of what it holds: it is
// never thrown away or rebuilt. A file that can't be read is left as it is,
// and Usage goes by the agents' records alone.

type agentHour struct {
	agent protocol.Kind
	// hour is when it starts, in seconds since 1970. It is an hour of UTC
	// whatever the clock, so that moving to another time zone doesn't cut the
	// same calls into other hours.
	hour int64
}

// share is what an hour's calls are told apart by.
type share struct {
	// at is when the slot they are summed in starts, in seconds since 1970:
	// the hour itself, or a half or a quarter of it where local midnight
	// falls inside one (see slot).
	at                  int64
	provider, model     string
	long, fast, advisor bool
}

type shareSum struct {
	tokens  protocol.Tokens
	write1h int64
	credits float64
}

type hourSums map[share]shareSum

func (h hourSums) total() (tokens int64, credits float64) {
	for _, s := range h {
		tokens += s.tokens.Total()
		credits += s.credits
	}
	return tokens, credits
}

// holdsMore says whether h counts more than o. Credits are added up in
// another order each time, so a hair's difference is none.
func (h hourSums) holdsMore(o hourSums) bool {
	tokens, credits := h.total()
	otherTokens, otherCredits := o.total()
	if tokens != otherTokens {
		return tokens > otherTokens
	}
	return credits > otherCredits+1e-6
}

// slots counts the parts the hour is told apart in.
func (h hourSums) slots() int {
	at := map[int64]bool{}
	for key := range h {
		at[key.at] = true
	}
	return len(at)
}

// between is the part of h in the slots that start from from to to, in
// seconds since 1970.
func (h hourSums) between(from, to int64) hourSums {
	part := hourSums{}
	for key, s := range h {
		if key.at >= from && key.at <= to {
			part[key] = s
		}
	}
	return part
}

func (h hourSums) same(o hourSums) bool {
	if len(h) != len(o) || h.holdsMore(o) || o.holdsMore(h) {
		return false
	}
	for key, s := range h {
		if other, ok := o[key]; !ok || other.tokens != s.tokens || other.write1h != s.write1h {
			return false
		}
	}
	return true
}

type sessionKey struct {
	kind    protocol.Kind
	session string
}

// sessionSlot is a conversation that spent something in the slot starting at
// at, in seconds since 1970.
type sessionSlot struct {
	sessionKey
	at int64
}

type history struct {
	mu       sync.Mutex
	db       *sql.DB
	hours    map[agentHour]hourSums
	sessions map[sessionSlot]bool
}

const historyVersion = 1

const historySchema = `
CREATE TABLE spent (
	agent TEXT NOT NULL,
	at INTEGER NOT NULL,
	provider TEXT NOT NULL,
	model TEXT NOT NULL,
	long INTEGER NOT NULL,
	fast INTEGER NOT NULL,
	advisor INTEGER NOT NULL,
	input INTEGER NOT NULL,
	cache_read INTEGER NOT NULL,
	cache_write INTEGER NOT NULL,
	cache_write_1h INTEGER NOT NULL,
	output INTEGER NOT NULL,
	credits REAL NOT NULL,
	PRIMARY KEY (agent, at, provider, model, long, fast, advisor)
) WITHOUT ROWID;
CREATE TABLE sessions (
	agent TEXT NOT NULL,
	session TEXT NOT NULL,
	at INTEGER NOT NULL,
	PRIMARY KEY (agent, session, at)
) WITHOUT ROWID;
PRAGMA user_version = 1;
`

func openHistory(path string) (*history, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, err
	}
	// Made before SQLite would, for its owner alone.
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	f.Close()
	u := url.URL{Scheme: "file", Path: filepath.ToSlash(path)}
	u.RawQuery = "_pragma=busy_timeout(5000)&_pragma=synchronous(FULL)"
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	h := &history{db: db, hours: map[agentHour]hourSums{}, sessions: map[sessionSlot]bool{}}
	if err := h.load(); err != nil {
		db.Close()
		return nil, err
	}
	return h, nil
}

func (h *history) load() error {
	var version int
	if err := h.db.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil {
		return err
	}
	switch {
	case version > historyVersion:
		return errors.New("written by a newer Agentman")
	case version == 0:
		tx, err := h.db.Begin()
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if _, err := tx.Exec(historySchema); err != nil {
			return err
		}
		return tx.Commit()
	}
	rows, err := h.db.Query(`SELECT agent, at, provider, model, long, fast, advisor, input, cache_read, cache_write, cache_write_1h, output, credits FROM spent`)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var at agentHour
		var key share
		var s shareSum
		if err := rows.Scan(&at.agent, &key.at, &key.provider, &key.model, &key.long, &key.fast, &key.advisor,
			&s.tokens.Input, &s.tokens.CacheRead, &s.tokens.CacheWrite, &s.write1h, &s.tokens.Output, &s.credits); err != nil {
			return err
		}
		at.hour = floor(key.at, 3600)
		if h.hours[at] == nil {
			h.hours[at] = hourSums{}
		}
		h.hours[at][key] = s
	}
	if err := rows.Err(); err != nil {
		return err
	}
	rows.Close()
	rows, err = h.db.Query(`SELECT agent, session, at FROM sessions`)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var s sessionSlot
		if err := rows.Scan(&s.kind, &s.session, &s.at); err != nil {
			return err
		}
		h.sessions[s] = true
	}
	return rows.Err()
}

// floor is the last multiple of width up to seconds, before 1970 too.
func floor(seconds, width int64) int64 { return seconds - ((seconds%width)+width)%width }

// slotAt is the quarter hour a call or a sum of them made at at, in
// nanoseconds, is kept under: every kind of slot starts on one.
func slotAt(at int64) int64 { return floor(time.Unix(0, at).Unix(), 15*60) }

func hourOf(at int64) int64 { return floor(time.Unix(0, at).Unix(), 3600) }

// byHour adds calls up by agent and hour.
func byHour(calls []spend) map[agentHour]hourSums {
	out := map[agentHour]hourSums{}
	for _, c := range calls {
		at := agentHour{c.label.agent, hourOf(c.at)}
		sums := out[at]
		if sums == nil {
			sums = hourSums{}
			out[at] = sums
		}
		key := share{at: slotAt(c.at), provider: c.label.provider, model: c.label.model, long: c.long, fast: c.fast, advisor: c.advisor}
		s := sums[key]
		s.tokens = s.tokens.Add(c.tokens)
		s.write1h += c.write1h
		s.credits += c.credits
		sums[key] = s
	}
	return out
}

// keep takes in everything the agents' records hold now. An hour they hold as
// much of as the history, or more, is written as they have it; one they hold
// less of has lost something, and stays as it was. So does one the history
// tells apart in smaller parts, kept before the clock moved to another zone.
func (h *history) keep(calls []spend) error {
	h.mu.Lock()
	defer h.mu.Unlock()
	changed := map[agentHour]hourSums{}
	for at, sums := range byHour(calls) {
		had := h.hours[at]
		if had.holdsMore(sums) || had.same(sums) || !sums.holdsMore(had) && had.slots() > sums.slots() {
			continue
		}
		changed[at] = sums
	}
	met := map[sessionSlot]bool{}
	for _, c := range calls {
		s := sessionSlot{sessionKey{c.label.agent, c.label.session}, slotAt(c.at)}
		if c.label.session != "" && !h.sessions[s] {
			met[s] = true
		}
	}
	if len(changed) == 0 && len(met) == 0 {
		return nil
	}
	tx, err := h.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	for at, sums := range changed {
		if _, err := tx.Exec(`DELETE FROM spent WHERE agent = ? AND at >= ? AND at < ?`, at.agent, at.hour, at.hour+3600); err != nil {
			return err
		}
		for key, s := range sums {
			if _, err := tx.Exec(`INSERT INTO spent VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
				at.agent, key.at, key.provider, key.model, key.long, key.fast, key.advisor,
				s.tokens.Input, s.tokens.CacheRead, s.tokens.CacheWrite, s.write1h, s.tokens.Output, s.credits); err != nil {
				return err
			}
		}
	}
	for s := range met {
		if _, err := tx.Exec(`INSERT OR IGNORE INTO sessions VALUES (?, ?, ?)`, s.kind, s.session, s.at); err != nil {
			return err
		}
	}
	if err := tx.Commit(); err != nil {
		return err
	}
	for at, sums := range changed {
		h.hours[at] = sums
	}
	for s := range met {
		h.sessions[s] = true
	}
	return nil
}

// first is when the earliest slot kept begins, in nanoseconds: 0 for none.
func (h *history) first() int64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	var first int64
	for _, sums := range h.hours {
		for key := range sums {
			if ns := key.at * int64(time.Second); first == 0 || ns < first {
				first = ns
			}
		}
	}
	return first
}

// fill puts back what calls lack of the slots from from to now: each hour the
// history holds more of is taken from it whole, or as much of it as the range
// takes in. It returns the calls, the sessions of those slots, and the calls
// put back and taken out, whose difference is what only the history still
// holds.
func (h *history) fill(calls []spend, from, now time.Time) (filled []spend, sessions map[sessionKey]bool, back, out []spend) {
	h.mu.Lock()
	defer h.mu.Unlock()
	start, end := from.UnixNano(), now.UnixNano()
	// A range starts where a slot does.
	first, last := from.Unix(), now.Unix()
	inRange := func(c spend) bool { return c.at >= start && c.at <= end }
	in := make([]spend, 0, len(calls))
	for _, c := range calls {
		if inRange(c) {
			in = append(in, c)
		}
	}
	have := byHour(in)
	fuller := map[agentHour]bool{}
	for at, sums := range h.hours {
		if at.hour+3600 <= first || at.hour > last {
			continue
		}
		if at.hour < first || at.hour+3600 > last {
			sums = sums.between(first, last)
		}
		if !sums.holdsMore(have[at]) {
			continue
		}
		fuller[at] = true
		for key, s := range sums {
			back = append(back, spend{
				at: key.at * int64(time.Second), label: &label{agent: at.agent, provider: key.provider, model: key.model},
				tokens: s.tokens, write1h: s.write1h, credits: s.credits, long: key.long, fast: key.fast, advisor: key.advisor,
			})
		}
	}
	sessions = map[sessionKey]bool{}
	for s := range h.sessions {
		if s.at >= first && s.at <= last {
			sessions[s.sessionKey] = true
		}
	}
	if len(fuller) == 0 {
		return calls, sessions, nil, nil
	}
	filled = make([]spend, 0, len(calls)+len(back))
	for _, c := range calls {
		if !inRange(c) || !fuller[agentHour{c.label.agent, hourOf(c.at)}] {
			filled = append(filled, c)
			continue
		}
		out = append(out, c)
		if c.label.session != "" {
			sessions[sessionKey{c.label.agent, c.label.session}] = true
		}
	}
	return append(filled, back...), sessions, back, out
}

// WithHistory names the file of what was spent that outlasts the agents'
// own records of it.
func WithHistory(path string) ScannerOption {
	return func(s *Scanner) { s.historyPath = path }
}

// Keep reads everything the agents' records hold and takes it into the
// history, before any of them is deleted. It says why when it can't.
func (s *Scanner) Keep(ctx context.Context, now time.Time) error {
	s.Summary(ctx, 0, now)
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.historyErr
}

// openHistoryLocked opens the history when it is first needed.
func (s *Scanner) openHistoryLocked() *history {
	if s.historyPath == "" || s.history != nil {
		return s.history
	}
	h, err := openHistory(s.historyPath)
	if err != nil {
		s.historyErr = fmt.Errorf("usage: the history of what was spent can't be read: %w", err)
		return nil
	}
	s.history, s.historyErr = h, nil
	return h
}
