package usage

import (
	"context"
	"encoding/hex"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// agyConversation writes one conversation holding a call with input fresh
// tokens, and returns its path.
func agyConversation(t *testing.T, home, name string, input uint64) string {
	t.Helper()
	path := filepath.Join(home, ".gemini", "antigravity-cli", "conversations", name+".db")
	step := pb{}.
		bytes(8, timestamp(time.Now().Add(-time.Hour))).
		bytes(9, agyUsage(1035, input, 5, 0, 0, "resp-"+name))
	sqliteDB(t, path, `
		create table gen_metadata (idx integer, data blob);
		create table steps (idx integer, metadata blob);
		insert into steps values (0, X'`+hex.EncodeToString(step)+`');`)
	return path
}

// A read cut off partway, as when the app that asked goes away, says nothing
// about the conversations it didn't get to: the next read reads them.
func TestAntigravityReadsAgainAfterACancelledRead(t *testing.T) {
	home := t.TempDir()
	agyConversation(t, home, "a", 100)
	agyConversation(t, home, "b", 20)
	s := NewScanner(home, WithCatalog(prices))
	since := time.Now().Add(-24 * time.Hour)

	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	s.antigravity.read(cancelled, s.antigravityRoots, since)

	records, skipped := s.antigravity.read(context.Background(), s.antigravityRoots, since)
	if skipped != 0 || len(records) != 2 {
		t.Fatalf("after a cancelled read: %d records, %d skipped, want 2 and 0", len(records), skipped)
	}
}

// Whoever asks gets everything, though another who asked for the same range
// first went away; and what was read is kept for the next to ask.
func TestSummaryFinishesForACallerThatLeft(t *testing.T) {
	home := t.TempDir()
	agyConversation(t, home, "a", 100)
	s := NewScanner(home, WithCatalog(prices))
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	now := time.Now()
	s.Summary(cancelled, 1, now)
	u := s.Summary(context.Background(), 1, now)
	if u.Skipped != 0 || u.Tokens.Input != 100 {
		t.Fatalf("got %d input, %d skipped, want 100 and 0", u.Tokens.Input, u.Skipped)
	}
}

// Failures an earlier version saved are read again rather than believed.
func TestAntigravityReadsAgainWhatTheCacheSaysFailed(t *testing.T) {
	home := t.TempDir()
	// The reader names it by its real path, as the cache then does.
	path, err := filepath.EvalSymlinks(agyConversation(t, home, "a", 100))
	if err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	fingerprint, _ := dbFingerprint(path, info)
	cachePath := filepath.Join(t.TempDir(), "usage-cache.bin")
	if err := writeDiskCache(cachePath, &diskCache{
		Version: usageCacheVersion, ZoneSig: zoneSig(time.Local),
		Antigravity: []diskAntigravityDB{{Path: path, Fingerprint: fingerprint, Err: true}},
	}); err != nil {
		t.Fatal(err)
	}
	s := NewScanner(home, WithCatalog(prices), WithCache(cachePath))
	t.Cleanup(func() { waitForCacheSave(t, s) })
	u := s.Summary(context.Background(), 1, time.Now())
	if u.Skipped != 0 || u.Tokens.Input != 100 {
		t.Fatalf("got %d input, %d skipped, want 100 and 0", u.Tokens.Input, u.Skipped)
	}
}

// waitForCacheSave waits for the cache a summary saves in the background.
// Called from t.Cleanup, it runs before the test's folders are removed.
func waitForCacheSave(t *testing.T, s *Scanner) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
		s.mu.Lock()
		saving := s.saving
		s.mu.Unlock()
		if !saving {
			return
		}
	}
	t.Fatal("the cache was still being saved after 5s")
}

// A conversation that can't be read is counted as such, keeps what was read
// of it before, and is read again once it can be. Trying again and failing
// again is no news to save.
func TestAntigravityKeepsWhatItHadOfAConversationItCannotRead(t *testing.T) {
	home := t.TempDir()
	path := agyConversation(t, home, "a", 100)
	s := NewScanner(home, WithCatalog(prices))
	since := time.Now().Add(-24 * time.Hour)
	read := func() (int, int) {
		records, skipped := s.antigravity.read(context.Background(), s.antigravityRoots, since)
		return len(records), skipped
	}
	if n, skipped := read(); n != 1 || skipped != 0 {
		t.Fatalf("first read: %d records, %d skipped", n, skipped)
	}
	good, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("this is not a database, though it is long enough to look like one at first"), 0o644); err != nil {
		t.Fatal(err)
	}
	if n, skipped := read(); n != 1 || skipped != 1 {
		t.Fatalf("broken: %d records, %d skipped, want what was read before and 1", n, skipped)
	}
	s.antigravity.dirty = false
	if n, skipped := read(); n != 1 || skipped != 1 || s.antigravity.dirty {
		t.Fatalf("still broken: %d records, %d skipped, to save %v", n, skipped, s.antigravity.dirty)
	}
	if err := os.WriteFile(path, good, 0o644); err != nil {
		t.Fatal(err)
	}
	if n, skipped := read(); n != 1 || skipped != 0 {
		t.Fatalf("mended: %d records, %d skipped", n, skipped)
	}
}
