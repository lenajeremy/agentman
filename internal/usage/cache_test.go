package usage

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestDiskCachePersistsAndTracksChangesAcrossRestarts(t *testing.T) {
	home := t.TempDir()
	cachePath := filepath.Join(t.TempDir(), "usage-cache.bin")
	at := time.Now().Add(-time.Hour).UTC().Format(time.RFC3339Nano)

	claudePath := filepath.Join(home, ".claude", "projects", "p", "s1.jsonl")
	carried := claudeLine("a", at, "claude-opus-5-5", 100, 0, 0, 500, 50)
	write(t, claudePath, carried, claudeLine("b", at, "claude-opus-5-5", 20, 0, 0, 0, 10))
	write(t, filepath.Join(home, ".claude", "projects", "p", "s2.jsonl"), carried)

	codexPath := filepath.Join(home, ".codex", "sessions", "2026", "12", "15", "rollout-1.jsonl")
	write(t, codexPath,
		`{"timestamp":"`+at+`","type":"turn_context","payload":{"model":"gpt-6.1-sol"}}`,
		`{"timestamp":"`+at+`","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":40},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":40}}}}`,
	)

	now := time.Now()
	s1 := NewScanner(home, WithCatalog(prices), WithCache(cachePath))
	t.Cleanup(func() { waitForCacheSave(t, s1) })
	u1 := s1.Summary(context.Background(), 7, now)
	if err := s1.SaveCache(); err != nil {
		t.Fatalf("SaveCache: %v", err)
	}
	if _, err := os.Stat(cachePath); err != nil {
		t.Fatalf("cache file missing: %v", err)
	}

	// A brand-new scanner restores state from disk and produces identical totals.
	s2 := NewScanner(home, WithCatalog(prices), WithCache(cachePath))
	t.Cleanup(func() { waitForCacheSave(t, s2) })
	u2 := s2.Summary(context.Background(), 7, now)
	if u2.Tokens != u1.Tokens || u2.Sessions != u1.Sessions || u2.Cost != u1.Cost {
		t.Fatalf("reloaded mismatch:\n got  %+v\n want %+v", u2, u1)
	}

	// Appending a streaming update to a cached Claude call updates only the delta,
	// proving deterministic call key hashes survive process restarts.
	appendLines(t, claudePath, claudeLine("b", at, "claude-opus-5-5", 20, 0, 0, 0, 110)+"\n")
	u3 := s2.Summary(context.Background(), 7, now)
	if u3.Tokens.Output != u1.Tokens.Output+100 || u3.Tokens.Input != u1.Tokens.Input {
		t.Fatalf("after streaming update: got %+v, want output=%d input=%d", u3.Tokens, u1.Tokens.Output+100, u1.Tokens.Input)
	}

	// Deleting a file removes its unique calls while preserving shared calls in the other log.
	if err := os.Remove(claudePath); err != nil {
		t.Fatal(err)
	}
	u4 := s2.Summary(context.Background(), 7, now)
	wantFresh := NewScanner(home, WithCatalog(prices)).Summary(context.Background(), 7, now)
	if u4.Tokens != wantFresh.Tokens || u4.Sessions != wantFresh.Sessions {
		t.Fatalf("after delete: got %+v, fresh %+v", u4, wantFresh)
	}
}

func TestPricesServesStaleDiskCatalogWithoutBlocking(t *testing.T) {
	home := t.TempDir()
	kept := filepath.Join(home, ".agentman", "models-dev.json")
	if err := os.MkdirAll(filepath.Dir(kept), 0o700); err != nil {
		t.Fatal(err)
	}
	staleJSON := `{"anthropic":{"models":{"claude-opus-5-5":{"cost":{"input":4,"output":20,"cache_read":0.2,"cache_write":5}}}}}`
	if err := os.WriteFile(kept, []byte(staleJSON), 0o600); err != nil {
		t.Fatal(err)
	}
	old := time.Now().Add(-48 * time.Hour)
	if err := os.Chtimes(kept, old, old); err != nil {
		t.Fatal(err)
	}

	updatedJSON := `{"anthropic":{"models":{"claude-opus-5-5":{"cost":{"input":9,"output":20,"cache_read":0.2,"cache_write":5}}}}}`
	var fetched atomic.Int32
	gate := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fetched.Add(1)
		<-gate
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(updatedJSON))
	}))
	defer srv.Close()

	p := NewPrices(home)
	p.url = srv.URL
	p.client = srv.Client()

	start := time.Now()
	cat := p.Catalog(context.Background())
	if elapsed := time.Since(start); elapsed > 500*time.Millisecond {
		close(gate)
		t.Fatalf("Catalog blocked for %v on stale disk cache", elapsed)
	}
	price, ok := cat.Lookup("anthropic", "claude-opus-5-5")
	if !ok || price.Input != 4 {
		close(gate)
		t.Fatalf("want stale cached input=4, got %+v ok=%v", price, ok)
	}
	close(gate)
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		if latest, ok := p.Catalog(context.Background()).Lookup("anthropic", "claude-opus-5-5"); ok && latest.Input == 9 {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("background refresh did not update catalog (fetched=%d)", fetched.Load())
}

func TestScannerCoalescesConcurrentSummaries(t *testing.T) {
	home := t.TempDir()
	at := time.Now().Add(-time.Hour).UTC().Format(time.RFC3339Nano)
	write(t, filepath.Join(home, ".claude", "projects", "p", "s1.jsonl"),
		claudeLine("a", at, "claude-opus-5-5", 10, 0, 0, 0, 5))
	s := NewScanner(home, WithCatalog(prices))
	now := time.Now()

	var wg sync.WaitGroup
	results := make([]int64, 6)
	for i := range results {
		wg.Add(1)
		go func() {
			defer wg.Done()
			results[i] = s.Summary(context.Background(), 30, now).Tokens.Total()
		}()
	}
	wg.Wait()
	for i, got := range results {
		if got != 15 {
			t.Errorf("caller %d got %d tokens, want 15", i, got)
		}
	}
}
