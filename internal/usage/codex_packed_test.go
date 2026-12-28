package usage

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/klauspost/compress/zstd"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// pack compresses a log as Codex does with older ones: beside it, under its
// name and .zst, last changed when the log was.
func pack(t *testing.T, path string) string {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	w, err := zstd.NewWriter(nil)
	if err != nil {
		t.Fatal(err)
	}
	packed := path + ".zst"
	if err := os.WriteFile(packed, w.EncodeAll(data, nil), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(packed, info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	return packed
}

// A conversation Codex compressed counts as it did before: once while both
// files are there, and still once the original is gone or comes back.
func TestCodexsCompressedLogsAreCounted(t *testing.T) {
	home := t.TempDir()
	at := time.Now().Add(-time.Hour).UTC().Format(time.RFC3339Nano)
	count := func(in, out int) string {
		return `{"timestamp":"` + at + `","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":` + itoa(in) +
			`,"output_tokens":` + itoa(out) + `},"last_token_usage":{"input_tokens":` + itoa(in) + `,"output_tokens":` + itoa(out) + `}}}}`
	}
	path := filepath.Join(home, ".codex/sessions/2026/10/31/rollout-old.jsonl")
	write(t, path, `{"timestamp":"`+at+`","type":"turn_context","payload":{"model":"gpt-6.1-sol"}}`, count(1000, 50))
	prices := Catalog{"openai": {"gpt-6.1-sol": {Input: 2, Output: 10}}}
	s := NewScanner(home, WithCatalog(prices))
	check := func(when string, s *Scanner, input int64) {
		t.Helper()
		u := s.Summary(context.Background(), 0, time.Now().Add(time.Duration(input)*time.Minute))
		if u.Tokens != (protocol.Tokens{Input: input, Output: 50}) || u.Sessions != 1 || u.Skipped != 0 {
			t.Errorf("%s: tokens %+v, %d sessions, %d skipped", when, u.Tokens, u.Sessions, u.Skipped)
		}
	}
	check("before", s, 1000)
	packed := pack(t, path)
	check("with both files", s, 1000)
	check("with both files, read afresh", NewScanner(home, WithCatalog(prices)), 1000)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	check("compressed", s, 1000)
	check("compressed, read afresh", NewScanner(home, WithCatalog(prices)), 1000)

	// Gone back to: Codex writes the log again and goes on with it.
	write(t, path, `{"timestamp":"`+at+`","type":"turn_context","payload":{"model":"gpt-6.1-sol"}}`, count(1000, 50), count(1500, 50))
	check("gone back to", s, 1500)
	if err := os.Remove(packed); err != nil {
		t.Fatal(err)
	}
	check("gone back to, the compressed one gone", s, 1500)
	// Compressed again, now longer.
	pack(t, path)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	check("compressed again", s, 1500)
}

// A compressed log cut short says so, rather than passing for a whole one.
func TestADamagedCompressedLogIsReported(t *testing.T) {
	home := t.TempDir()
	path := filepath.Join(home, ".codex/sessions/2026/10/31/rollout-bad.jsonl.zst")
	write(t, path, "not compressed at all")
	u := NewScanner(home, WithCatalog(Catalog{"openai": {}})).Summary(context.Background(), 0, time.Now())
	if u.Skipped != 1 || u.Tokens.Total() != 0 {
		t.Errorf("skipped %d, tokens %+v", u.Skipped, u.Tokens)
	}
}
