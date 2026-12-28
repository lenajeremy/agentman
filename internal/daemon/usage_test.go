package daemon

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/usage"
)

// Usage is asked for by days, and answered from the agents' own records.
func TestUsageIsSummedFromTheAgentsRecords(t *testing.T) {
	home := t.TempDir()
	at := time.Now().Add(-time.Hour).UTC().Format(time.RFC3339Nano)
	line := `{"type":"assistant","timestamp":"` + at + `","sessionId":"s1","requestId":"r1","message":{"id":"m1","model":"claude-opus-5-5",` +
		`"usage":{"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":100}}}`
	path := filepath.Join(home, ".claude", "projects", "p", "s1.jsonl")
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(line+"\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	d, _ := agentWithSource(t, &streamingSource{})
	d.usage = usage.NewScanner(home, usage.WithCatalog(usage.Catalog{
		"anthropic": {"claude-opus-5-5": {Input: 4, Output: 20}},
	}))

	event := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqUsage, Days: 7})
	if event.Type != protocol.EvtUsage || event.Usage == nil {
		t.Fatalf("event = %+v", event)
	}
	u := event.Usage
	if u.Days != 7 || len(u.Buckets) != 7 || u.Tokens.Total() != 1100 || u.Cost.Total() != (1000*4+100*20)/1e6 {
		t.Errorf("usage = %+v", u)
	}

	bad := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqUsage, Days: 3})
	if bad.Type != protocol.EvtError || !strings.Contains(bad.Error, "1, 7, 30, 90, 180 or 365") {
		t.Errorf("3 days = %+v", bad)
	}
}

// A conversation deleted after it was counted stays in Usage, also for a
// daemon started later.
func TestUsageOutlastsTheAgentsRecords(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	at := time.Now().Add(-50 * time.Hour).UTC().Format(time.RFC3339Nano)
	line := `{"type":"assistant","timestamp":"` + at + `","sessionId":"s1","requestId":"r1","message":{"id":"m1","model":"claude-opus-5-5",` +
		`"usage":{"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":100}}}`
	path := filepath.Join(home, ".claude", "projects", "p", "s1.jsonl")
	catalog := filepath.Join(home, ".agentman", "models-dev.json")
	for name, text := range map[string]string{
		path:    line + "\n",
		catalog: `{"anthropic":{"models":{"claude-opus-5-5":{"cost":{"input":4,"output":20}}}}}`,
	} {
		if err := os.MkdirAll(filepath.Dir(name), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(name, []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	ask := func(d *Daemon, days int) *protocol.Usage {
		t.Helper()
		event := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqUsage, Days: days})
		if event.Usage == nil {
			t.Fatalf("event = %+v", event)
		}
		return event.Usage
	}
	history := filepath.Join(home, ".agentman", "usage-history.db")
	first, _ := agentWithSource(t, &streamingSource{})
	first.SetUsageHistoryFile(history)
	before := ask(first, 0)
	if before.Tokens.Total() != 1100 || before.Kept != nil {
		t.Fatalf("before: %+v", before)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	second, _ := agentWithSource(t, &streamingSource{})
	second.SetUsageHistoryFile(history)
	for _, days := range []int{0, 7} {
		u := ask(second, days)
		if u.Tokens != before.Tokens || u.Cost != before.Cost || u.Sessions != 1 || u.Kept == nil || u.Kept.Tokens.Total() != 1100 {
			t.Errorf("%d days: %+v", days, u)
		}
	}
}
