package usage

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// TestKeepingThisMacsRunsLeavesUsageAlone reads this Mac's Antigravity
// conversations, read only, when AGENTMAN_USAGE_REAL is set: it keeps what
// Agentman's own runs cost in a file of its own, then reads Usage as if those
// conversations were deleted. Every range must come out as it was.
func TestKeepingThisMacsRunsLeavesUsageAlone(t *testing.T) {
	if os.Getenv("AGENTMAN_USAGE_REAL") == "" {
		t.Skip("reads this Mac's records: set AGENTMAN_USAGE_REAL=1")
	}
	ctx := context.Background()
	home, err := os.UserHomeDir()
	if err != nil {
		t.Fatal(err)
	}
	catalog := readCatalog(filepath.Join(home, ".agentman", "models-dev.json"))
	if len(catalog) == 0 {
		t.Fatal("no prices")
	}
	// Antigravity's records alone: other agents' logs grow as they work.
	empty := t.TempDir()
	keptFile := filepath.Join(t.TempDir(), "usage-kept.jsonl")
	scanner := func(kept string) *Scanner {
		var options []ScannerOption
		if kept != "" {
			options = append(options, WithKept(kept))
		}
		s := NewScanner(empty, WithCatalog(catalog), options...)
		s.antigravityRoots = antigravityRoots(home)
		return s
	}
	now := time.Now()
	read := func(s *Scanner) (string, []protocol.Usage) {
		var all []protocol.Usage
		for _, days := range []int{0, 1, 7, 30, 90, 180, 365} {
			all = append(all, s.Summary(ctx, days, now))
		}
		out, _ := json.Marshal(all)
		return string(out), all
	}

	start := time.Now()
	before, summaries := read(scanner(""))
	t.Logf("read in %s: all time %d tokens, $%.2f, %d sessions, %d unread",
		time.Since(start).Round(time.Millisecond), summaries[0].Tokens.Total(), summaries[0].Cost.Total(), summaries[0].Sessions, summaries[0].Skipped)

	s := scanner(keptFile)
	runs, err := s.AgentmanAntigravityRuns(ctx)
	if err != nil {
		t.Fatal(err)
	}
	ids := make([]string, len(runs))
	for i, r := range runs {
		ids[i] = r.ID
	}
	start = time.Now()
	var kept []string
	for i := 0; i < len(ids); i += 100 {
		batch, err := s.KeepAntigravity(ctx, ids[i:min(i+100, len(ids))]...)
		if err != nil {
			t.Fatal(err)
		}
		kept = append(kept, batch...)
	}
	info, _ := os.Stat(keptFile)
	t.Logf("Agentman's runs: %d found, %d kept in %s, the file %d KB", len(ids), len(kept), time.Since(start).Round(time.Millisecond), info.Size()>>10)

	gone := map[string]bool{}
	withCalls := 0
	_, all := loadKeptUsage(keptFile)
	for _, c := range all {
		calls := 0
		for _, copy := range c.Copies {
			gone[copy.Path] = true
			calls += len(copy.Calls)
		}
		if calls > 0 {
			withCalls++
		}
	}
	for _, id := range kept {
		gone[filepath.Join(home, ".gemini", "antigravity-cli", "conversations", id+".db")] = true
	}
	t.Logf("%d of them used tokens; %d files read as deleted", withCalls, len(gone))
	after := scanner(keptFile)
	after.antigravity.gone = gone
	got, summaries := read(after)
	if err := sameUsage(before, got); err != nil {
		if dir := os.Getenv("AGENTMAN_USAGE_DUMP"); dir != "" {
			_ = os.WriteFile(filepath.Join(dir, "before.json"), []byte(before), 0o600)
			_ = os.WriteFile(filepath.Join(dir, "after.json"), []byte(got), 0o600)
		}
		t.Fatalf("usage changed once Agentman's runs were read as deleted: %v", err)
	}
	t.Logf("the same with them deleted: all time %d tokens, $%.2f, %d sessions", summaries[0].Tokens.Total(), summaries[0].Cost.Total(), summaries[0].Sessions)

	without := scanner("")
	without.antigravity.gone = gone
	_, lost := read(without)
	t.Logf("deleted without keeping them: all time %d tokens, $%.2f, %d sessions", lost[0].Tokens.Total(), lost[0].Cost.Total(), lost[0].Sessions)
}

// sameUsage is whether two summaries agree: every count exactly, and every
// cost to a millionth of a cent, as sums of the same costs added in another
// order differ in their last digits.
func sameUsage(a, b string) error {
	var x, y any
	if err := json.Unmarshal([]byte(a), &x); err != nil {
		return err
	}
	if err := json.Unmarshal([]byte(b), &y); err != nil {
		return err
	}
	var walk func(x, y any, path string) error
	walk = func(x, y any, path string) error {
		switch x := x.(type) {
		case map[string]any:
			y, ok := y.(map[string]any)
			if !ok || len(x) != len(y) {
				return fmt.Errorf("%s: %v, then %v", path, x, y)
			}
			for k := range x {
				if err := walk(x[k], y[k], path+"."+k); err != nil {
					return err
				}
			}
		case []any:
			y, ok := y.([]any)
			if !ok || len(x) != len(y) {
				return fmt.Errorf("%s: %d items, then %d", path, len(x), len(y))
			}
			for i := range x {
				if err := walk(x[i], y[i], fmt.Sprintf("%s[%d]", path, i)); err != nil {
					return err
				}
			}
		case float64:
			y, ok := y.(float64)
			// Counts are whole: any difference in one is more than this.
			if !ok || math.Abs(x-y) > 1e-8 {
				return fmt.Errorf("%s: %v, then %v", path, x, y)
			}
		default:
			if x != y {
				return fmt.Errorf("%s: %v, then %v", path, x, y)
			}
		}
		return nil
	}
	return walk(x, y, "")
}
