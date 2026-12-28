package usage

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

var historyPrices = Catalog{
	"anthropic": {"claude-opus-5-5": {Input: 4, Output: 20, CacheRead: 0.2, CacheWrite: 5}},
	"openai":    {"gpt-6.1-sol": {Input: 2, Output: 10}},
}

// ranges are every range's summary but for Kept, to compare before and after.
func ranges(t *testing.T, s *Scanner, now time.Time) string {
	t.Helper()
	all := map[int]protocol.Usage{}
	for days := range map[int]bool{0: true, 1: true, 7: true, 30: true, 90: true, 180: true, 365: true} {
		u := s.Summary(context.Background(), days, now)
		u.Kept = nil
		all[days] = u
	}
	return rounded(t, all)
}

// rounded is v as JSON, its dollars to a billionth: added up in another
// order they differ past that.
func rounded(t *testing.T, v any) string {
	t.Helper()
	data, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	var tree any
	if err := json.Unmarshal(data, &tree); err != nil {
		t.Fatal(err)
	}
	var round func(any) any
	round = func(v any) any {
		switch v := v.(type) {
		case float64:
			return math.Round(v*1e9) / 1e9
		case []any:
			for i := range v {
				v[i] = round(v[i])
			}
		case map[string]any:
			for k := range v {
				v[k] = round(v[k])
			}
		}
		return v
	}
	if data, err = json.Marshal(round(tree)); err != nil {
		t.Fatal(err)
	}
	return string(data)
}

type historyLab struct {
	t       *testing.T
	home    string
	history string
	now     time.Time
}

func newHistoryLab(t *testing.T) historyLab {
	home := t.TempDir()
	return historyLab{t: t, home: home, history: filepath.Join(home, ".agentman", "usage-history.db"), now: time.Now().Truncate(time.Hour).Add(30 * time.Minute)}
}

// scanner is a new one each time, as after the daemon restarts.
func (l historyLab) scanner(options ...ScannerOption) *Scanner {
	return NewScanner(l.home, WithCatalog(historyPrices), append(options, WithHistory(l.history))...)
}

func (l historyLab) claude(name string, lines ...string) string {
	path := filepath.Join(l.home, ".claude", "projects", "p", name+".jsonl")
	write(l.t, path, lines...)
	return path
}

func (l historyLab) ago(d time.Duration) string { return l.now.Add(-d).UTC().Format(time.RFC3339Nano) }

func (l historyLab) remove(path string) {
	l.t.Helper()
	if err := os.Remove(path); err != nil {
		l.t.Fatal(err)
	}
}

const day = 24 * time.Hour

// What a conversation cost stays in every range once it is deleted: to the
// same scanner, to one made later, and with the cache gone too.
func TestADeletedConversationStaysCounted(t *testing.T) {
	l := newHistoryLab(t)
	old := l.claude("old",
		claudeLine("m1", l.ago(40*day), "claude-opus-5-5", 100, 2000, 1500, 9000, 70),
		claudeLine("m2", l.ago(3*day), "claude-opus-5-5", 10, 200, 0, 900, 7))
	l.claude("new", claudeLine("m3", l.ago(2*time.Hour), "claude-opus-5-5", 1, 2, 0, 3, 4))
	s := l.scanner()
	before := ranges(t, s, l.now)
	if u := s.Summary(context.Background(), 0, l.now); u.Kept != nil || u.Tokens.Total() != 11170+1117+10 {
		t.Fatalf("before: %+v, kept %+v", u.Tokens, u.Kept)
	}
	l.remove(old)
	later := l.now.Add(time.Minute)
	for name, s := range map[string]*Scanner{"the same scanner": s, "a new one": l.scanner()} {
		if got := ranges(t, s, l.now); got != before {
			t.Errorf("%s: after\n%s\nbefore\n%s", name, got, before)
		}
		u := s.Summary(context.Background(), 0, later)
		want := protocol.Tokens{Input: 110, CacheRead: 9900, CacheWrite: 2200, Output: 77}
		if u.Kept == nil || u.Kept.Tokens != want {
			t.Errorf("%s: kept %+v", name, u.Kept)
		}
		if u := s.Summary(context.Background(), 7, later); u.Kept == nil || u.Kept.Tokens.Total() != 1117 {
			t.Errorf("%s: kept over 7 days %+v", name, u.Kept)
		}
		if u := s.Summary(context.Background(), 1, later); u.Kept != nil {
			t.Errorf("%s: kept over a day %+v", name, u.Kept)
		}
	}
	// Without the history they are gone.
	if u := NewScanner(l.home, WithCatalog(historyPrices)).Summary(context.Background(), 0, l.now); u.Tokens.Total() != 10 {
		t.Errorf("without: %+v", u.Tokens)
	}
}

// A conversation carried on in another file holds the first one's calls too:
// with the first deleted, they are counted once still.
func TestACallHeldTwiceStaysCountedOnce(t *testing.T) {
	l := newHistoryLab(t)
	first := claudeLine("m1", l.ago(10*day), "claude-opus-5-5", 100, 0, 0, 0, 5)
	a := l.claude("a", first, claudeLine("m2", l.ago(10*day), "claude-opus-5-5", 50, 0, 0, 0, 5))
	l.claude("b", first, claudeLine("m3", l.ago(day), "claude-opus-5-5", 7, 0, 0, 0, 5))
	s := l.scanner()
	before := s.Summary(context.Background(), 0, l.now).Tokens
	l.remove(a)
	for range 2 {
		if got := l.scanner().Summary(context.Background(), 0, l.now).Tokens; got != before || got.Input != 157 {
			t.Errorf("after %+v, before %+v", got, before)
		}
	}
}

// Moved, compressed or put back, a conversation counts once; and one written
// to after others are deleted adds what is new.
func TestTheHistoryAddsNothingToWhatIsThere(t *testing.T) {
	l := newHistoryLab(t)
	path := l.claude("a", claudeLine("m1", l.ago(5*day), "claude-opus-5-5", 100, 0, 0, 0, 5))
	s := l.scanner()
	before := ranges(t, s, l.now)
	moved := filepath.Join(l.home, ".claude", "projects", "elsewhere", "a.jsonl")
	if err := os.MkdirAll(filepath.Dir(moved), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(path, moved); err != nil {
		t.Fatal(err)
	}
	if got := ranges(t, s, l.now); got != before {
		t.Errorf("moved: %s\nbefore %s", got, before)
	}
	aside := filepath.Join(l.home, "aside")
	if err := os.Rename(moved, aside); err != nil {
		t.Fatal(err)
	}
	if got := ranges(t, l.scanner(), l.now); got != before {
		t.Errorf("gone: %s\nbefore %s", got, before)
	}
	if err := os.Rename(aside, moved); err != nil {
		t.Fatal(err)
	}
	if got := ranges(t, l.scanner(), l.now); got != before {
		t.Errorf("put back: %s\nbefore %s", got, before)
	}
	l.remove(moved)
	l.claude("b", claudeLine("m2", l.ago(time.Hour), "claude-opus-5-5", 30, 0, 0, 0, 5))
	if u := l.scanner().Summary(context.Background(), 0, l.now); u.Tokens.Input != 130 || u.Sessions != 1 {
		t.Errorf("with a new one: %+v in %d sessions", u.Tokens, u.Sessions)
	}
}

// Another clock cuts the calls into other slots, and a new price list may
// tell long prompts apart at another length: neither makes them count twice.
func TestAnotherClockOrPriceListCountsTheSame(t *testing.T) {
	l := newHistoryLab(t)
	at := l.now.Add(-5 * day).Truncate(time.Hour)
	path := l.claude("a",
		claudeLine("m1", at.Add(5*time.Minute).UTC().Format(time.RFC3339Nano), "claude-opus-5-5", 100, 0, 0, 0, 5),
		claudeLine("m2", at.Add(50*time.Minute).UTC().Format(time.RFC3339Nano), "claude-opus-5-5", 300, 0, 0, 0, 5))
	l.scanner().Summary(context.Background(), 0, l.now.UTC())
	kolkata, err := time.LoadLocation("Asia/Kolkata")
	if err != nil {
		t.Skip(err)
	}
	dearer := Catalog{"anthropic": {"claude-opus-5-5": {Input: 4, Output: 20, Above: &Price{Input: 8, Output: 40}, AboveTokens: 200}}}
	for _, there := range []bool{true, false} {
		if !there {
			l.remove(path)
		}
		for _, days := range []int{0, 7, 30} {
			s := NewScanner(l.home, WithCatalog(dearer), WithHistory(l.history))
			if u := s.Summary(context.Background(), days, l.now.In(kolkata)); u.Tokens.Input != 400 || u.Tokens.Output != 10 {
				t.Errorf("there %v, %d days: %+v", there, days, u.Tokens)
			}
		}
	}
}

// Where the clock is set off UTC by part of an hour, local midnight falls
// inside an hour of UTC: what was spent just before and after it stays on its
// own day, and in the ranges that start there, once it is deleted.
func TestMidnightInsideAnHourStaysOnItsDay(t *testing.T) {
	for _, zone := range []string{"Asia/Kolkata", "Asia/Kathmandu", "America/St_Johns", "Africa/Lagos"} {
		t.Run(zone, func(t *testing.T) {
			loc, err := time.LoadLocation(zone)
			if err != nil {
				t.Skip(err)
			}
			l := newHistoryLab(t)
			l.now = time.Date(2026, 12, 20, 15, 5, 0, 0, loc)
			var logs []string
			for i, days := range []int{1, 6, 29, 89} {
				midnight := time.Date(2026, 12, 20-days, 0, 0, 0, 0, loc)
				for j, at := range []time.Time{midnight.Add(-20 * time.Minute), midnight.Add(-time.Second), midnight, midnight.Add(10 * time.Minute)} {
					n := i*4 + j
					line := claudeLine(fmt.Sprintf("m%d", n), at.UTC().Format(time.RFC3339Nano), "claude-opus-5-5", 1<<n, 0, 0, 0, 1)
					line = strings.Replace(line, `"sessionId":"s1"`, fmt.Sprintf(`"sessionId":"s%d"`, n), 1)
					logs = append(logs, l.claude(fmt.Sprintf("s%d", n), line))
				}
			}
			s := l.scanner()
			before := ranges(t, s, l.now)
			if u := s.Summary(context.Background(), 7, l.now); u.Tokens.Input != 1|2|4|8|1<<6|1<<7 || u.Sessions != 6 {
				t.Fatalf("seven days: %b in %d sessions", u.Tokens.Input, u.Sessions)
			}
			// Some of an hour's calls go, then all of them.
			for i, path := range logs {
				if i%2 == 0 {
					l.remove(path)
				}
			}
			if got := ranges(t, l.scanner(), l.now); got != before {
				t.Errorf("half deleted:\n%s\nbefore\n%s", got, before)
			}
			for i, path := range logs {
				if i%2 == 1 {
					l.remove(path)
				}
			}
			if got := ranges(t, l.scanner(), l.now); got != before {
				t.Errorf("all deleted:\n%s\nbefore\n%s", got, before)
			}
			// Read meanwhile by a clock that cuts whole hours, they are kept in
			// the parts they were in.
			l.scanner().Summary(context.Background(), 0, l.now.UTC())
			if got := ranges(t, l.scanner(), l.now); got != before {
				t.Errorf("after another clock:\n%s\nbefore\n%s", got, before)
			}
		})
	}
}

// The clock moved while the logs were there, there and back: the smaller parts
// are the ones kept.
func TestTheSmallerPartsAreKept(t *testing.T) {
	l := newHistoryLab(t)
	loc, err := time.LoadLocation("Asia/Kolkata")
	if err != nil {
		t.Skip(err)
	}
	l.now = time.Date(2026, 12, 20, 15, 5, 0, 0, loc)
	midnight := time.Date(2026, 12, 14, 0, 0, 0, 0, loc)
	path := l.claude("a",
		claudeLine("m1", midnight.Add(-10*time.Minute).UTC().Format(time.RFC3339Nano), "claude-opus-5-5", 100, 0, 0, 0, 1),
		claudeLine("m2", midnight.Add(10*time.Minute).UTC().Format(time.RFC3339Nano), "claude-opus-5-5", 300, 0, 0, 0, 1))
	before := ranges(t, l.scanner(), l.now)
	l.scanner().Summary(context.Background(), 0, l.now.UTC())
	l.remove(path)
	if got := ranges(t, l.scanner(), l.now); got != before {
		t.Errorf("after\n%s\nbefore\n%s", got, before)
	}
}

// Every agent's calls are kept, Codex's and those billed in credits too.
func TestEveryAgentIsKept(t *testing.T) {
	l := newHistoryLab(t)
	h, err := openHistory(l.history)
	if err != nil {
		t.Fatal(err)
	}
	at := l.now.Add(-9 * day)
	calls := spends([]Record{
		{Agent: protocol.KindCodex, Session: "c", Model: "gpt-6.1-sol", Provider: "openai", At: at, Tokens: protocol.Tokens{Input: 10, Output: 1}},
		{Agent: protocol.KindKiro, Session: "k", Model: "auto", At: at, Credits: 0.1},
		{Agent: protocol.KindKiro, Session: "k", Model: "auto", At: at, Credits: 0.2},
		{Agent: protocol.KindClaude, Session: "f", Model: "claude-opus-5-5", Provider: "anthropic", At: at, Tokens: protocol.Tokens{Input: 5}, Mode: modeFast},
		{Agent: protocol.KindClaude, Session: "f", Model: "claude-opus-5-5", Provider: "anthropic", At: at, Tokens: protocol.Tokens{Input: 6}, Mode: modeAdvisor},
	}, historyPrices)
	if err := h.keep(calls); err != nil {
		t.Fatal(err)
	}
	from, unit := Window(30, l.now)
	want := summarize(calls, nil, historyPrices, 30, from, unit, l.now, 0)
	h.db.Close()
	u := l.scanner().Summary(context.Background(), 30, l.now)
	if u.Kept == nil || u.Kept.Tokens != want.Tokens {
		t.Errorf("kept %+v", u.Kept)
	}
	u.Kept = nil
	if got, expected := rounded(t, u), rounded(t, want); got != expected {
		t.Errorf("got  %s\nwant %s", got, expected)
	}
}

// An hour read short, as when a log can't be opened, takes nothing away.
func TestTheHistoryNeverGoesDown(t *testing.T) {
	l := newHistoryLab(t)
	h, err := openHistory(l.history)
	if err != nil {
		t.Fatal(err)
	}
	call := func(input int64) []spend {
		return spends([]Record{{Agent: protocol.KindClaude, Session: "s", Model: "claude-opus-5-5", Provider: "anthropic", At: l.now.Add(-day), Tokens: protocol.Tokens{Input: input}}}, historyPrices)
	}
	for _, step := range []struct{ read, want int64 }{{10, 10}, {4, 10}, {25, 25}, {0, 25}, {25, 25}} {
		if err := h.keep(call(step.read)); err != nil {
			t.Fatal(err)
		}
		if got := l.scanner().Summary(context.Background(), 0, l.now).Tokens.Input; got != step.want {
			t.Errorf("read %d: %d, want %d", step.read, got, step.want)
		}
	}
}

// A history that can't be read is left as it is, and Usage goes on without.
func TestAnUnreadableHistoryIsLeftAlone(t *testing.T) {
	for name, make := range map[string]func(t *testing.T, path string){
		"damaged": func(t *testing.T, path string) { write(t, path, "this is no database, whatever its name says") },
		"newer": func(t *testing.T, path string) {
			h, err := openHistory(path)
			if err != nil {
				t.Fatal(err)
			}
			defer h.db.Close()
			if _, err := h.db.Exec(`PRAGMA user_version = 99`); err != nil {
				t.Fatal(err)
			}
		},
	} {
		t.Run(name, func(t *testing.T) {
			l := newHistoryLab(t)
			l.claude("a", claudeLine("m1", l.ago(day), "claude-opus-5-5", 100, 0, 0, 0, 5))
			make(t, l.history)
			before, err := os.ReadFile(l.history)
			if err != nil {
				t.Fatal(err)
			}
			s := l.scanner()
			if err := s.Keep(context.Background(), l.now); err == nil {
				t.Error("no word of it")
			}
			if u := s.Summary(context.Background(), 0, l.now); u.Tokens.Input != 100 {
				t.Errorf("tokens %+v", u.Tokens)
			}
			if after, _ := os.ReadFile(l.history); string(after) != string(before) {
				t.Error("the file was written to")
			}
		})
	}
}

// The file is for its owner alone.
func TestTheHistoryIsPrivate(t *testing.T) {
	l := newHistoryLab(t)
	if err := l.scanner().Keep(context.Background(), l.now); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(l.history)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o600 {
		t.Errorf("mode %v", info.Mode())
	}
}
