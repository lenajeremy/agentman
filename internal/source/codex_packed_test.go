package source

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/klauspost/compress/zstd"

	"github.com/lenajeremy/agentman/internal/protocol"
)

const packedThread = "01a21c54-5292-7542-8869-d44ee22c3637"

// packedRollout writes a conversation of turns turns, the way Codex files it.
func packedRollout(t *testing.T, home, cwd string, turns int) string {
	t.Helper()
	var log strings.Builder
	fmt.Fprintf(&log, `{"timestamp":"2026-10-05T10:00:00.000Z","type":"session_meta","payload":{"id":%q,"timestamp":"2026-10-05T10:00:00.000Z","cwd":%q}}`+"\n", packedThread, cwd)
	fmt.Fprintf(&log, `{"timestamp":"2026-10-05T10:00:01.000Z","type":"turn_context","payload":{"cwd":%q,"model":"gpt-6.1-sol"}}`+"\n", cwd)
	for i := range turns {
		item := `{"timestamp":"2026-10-05T10:%02d:%02d.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":%q,"id":"m%d-%d","content":[{"type":"text","text":%q}]}}}` + "\n"
		fmt.Fprintf(&log, item, i%60, 2, "UserMessage", i, 0, fmt.Sprintf("question %d", i))
		fmt.Fprintf(&log, item, i%60, 3, "AgentMessage", i, 1, fmt.Sprintf("answer %d %s", i, strings.Repeat("words ", 200)))
	}
	path := filepath.Join(home, ".codex", "sessions", "2026", "10", "05", "rollout-2026-10-05T10-00-00-"+packedThread+".jsonl")
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(log.String()), 0o600); err != nil {
		t.Fatal(err)
	}
	at := time.Date(2026, 10, 5, 11, 0, 0, 0, time.UTC)
	if err := os.Chtimes(path, at, at); err != nil {
		t.Fatal(err)
	}
	return path
}

// pack compresses a rollout as Codex does: same date, the original deleted.
func pack(t *testing.T, path string) string {
	t.Helper()
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	writer, err := zstd.NewWriter(nil)
	if err != nil {
		t.Fatal(err)
	}
	defer writer.Close()
	if err := os.WriteFile(path+packedSuffix, writer.EncodeAll(raw, nil), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(path+packedSuffix, info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	return path + packedSuffix
}

func readWhole(t *testing.T, src *CodexSource, id string) []protocol.Page {
	t.Helper()
	var pages []protocol.Page
	before := ""
	for {
		page, err := src.Page(context.Background(), id, before, 20)
		if err != nil {
			t.Fatal(err)
		}
		pages = append(pages, page)
		if !page.HasMore {
			return pages
		}
		before = page.NextCursor
	}
}

// A conversation Codex compressed is listed and read as it was before.
func TestCodexHistoryReadsCompressedConversations(t *testing.T) {
	home, cwd := t.TempDir(), t.TempDir()
	path := packedRollout(t, home, cwd, 70)
	ctx := context.Background()
	look := func() ([]protocol.Session, []protocol.Folder, *CodexSource) {
		t.Helper()
		src, err := NewCodexSource(home)
		if err != nil {
			t.Fatal(err)
		}
		past, err := src.Past(ctx, cwd, 0)
		if err != nil {
			t.Fatal(err)
		}
		folders, err := src.Directories(ctx)
		if err != nil {
			t.Fatal(err)
		}
		return past, folders, src
	}
	past, folders, src := look()
	if len(past) != 1 || past[0].Model != "gpt-6.1-sol" || past[0].Name == "" || len(folders) != 1 {
		t.Fatalf("plain: %+v, %+v", past, folders)
	}
	pages := readWhole(t, src, past[0].ID)
	// The header lines alone are left for an eighth.
	if len(pages) != 8 || len(pages[6].Messages) != 20 || pages[6].Messages[0].Text != "question 0" {
		t.Fatalf("%d pages, the last %+v", len(pages), pages[len(pages)-1])
	}

	packed := pack(t, path)
	// Compressed since it was listed: it still opens.
	if got := readWhole(t, src, past[0].ID); !reflect.DeepEqual(got, pages) {
		t.Error("reads differently, compressed after it was listed")
	}
	packedPast, packedFolders, src := look()
	if !reflect.DeepEqual(packedPast, past) || !reflect.DeepEqual(packedFolders, folders) {
		t.Errorf("listed differently: %+v, %+v; were %+v, %+v", packedPast, packedFolders, past, folders)
	}
	if got := readWhole(t, src, past[0].ID); !reflect.DeepEqual(got, pages) {
		t.Error("reads differently, compressed")
	}

	// Both there, halfway through Codex swapping them: listed once, from the
	// plain one, which is the one it adds to.
	packedRollout(t, home, cwd, 70)
	if all := src.allRollouts(); len(all) != 1 || all[0].path != path {
		t.Errorf("with both there: %+v", all)
	}
	// Written out again since it was listed.
	if err := os.Remove(packed); err != nil {
		t.Fatal(err)
	}
	if got := readWhole(t, src, past[0].ID); !reflect.DeepEqual(got, pages) {
		t.Error("reads differently, written out again after it was listed")
	}
}

// A live session is never watched through a compressed copy: Codex writes the
// rollout out again before it adds to it.
func TestCodexThreadRolloutIsThePlainFile(t *testing.T) {
	home, cwd := t.TempDir(), t.TempDir()
	path := packedRollout(t, home, cwd, 1)
	pack(t, path)
	src, err := NewCodexSource(home)
	if err != nil {
		t.Fatal(err)
	}
	if got := src.threadRollout(packedThread, nil); got != path {
		t.Errorf("found among all: %q", got)
	}
	if _, err := src.Past(context.Background(), cwd, 0); err != nil {
		t.Fatal(err)
	}
	if got := src.threadRollout(packedThread, nil); got != path {
		t.Errorf("found in history: %q", got)
	}
}

// A damaged file fails its own page and is left out of the list, and nothing
// stays unpacked once the reading is over.
func TestCodexUnpackedCopiesAreLetGo(t *testing.T) {
	home, cwd := t.TempDir(), t.TempDir()
	temp := t.TempDir()
	t.Setenv("TMPDIR", temp)
	packed := pack(t, packedRollout(t, home, cwd, 30))
	src, err := NewCodexSource(home)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	past, err := src.Past(ctx, cwd, 0)
	if err != nil || len(past) != 1 {
		t.Fatalf("%+v, %v", past, err)
	}
	var readers sync.WaitGroup
	for range 8 {
		readers.Add(1)
		go func() {
			defer readers.Done()
			if _, err := src.Page(ctx, past[0].ID, "", 20); err != nil {
				t.Error(err)
			}
		}()
	}
	readers.Wait()
	if left, _ := os.ReadDir(temp); len(left) != 0 {
		t.Errorf("left in the temporary folder: %v", left)
	}
	if len(src.unpacked.logs) != 1 {
		t.Fatalf("kept %d copies of one rollout", len(src.unpacked.logs))
	}
	log := src.unpacked.logs[0]
	src.unpacked.expire(log)
	if log.file == nil {
		t.Error("let go while still fresh")
	}
	log.used = time.Now().Add(-2 * unpackedFor)
	src.unpacked.expire(log)
	if log.file != nil || len(src.unpacked.logs) != 0 {
		t.Error("still held after its time")
	}

	raw, err := os.ReadFile(packed)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(packed, raw[:len(raw)/2], 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := src.Page(ctx, past[0].ID, "", 20); err == nil {
		t.Error("half a file read as a whole one")
	}
	if len(src.unpacked.logs) != 0 {
		t.Error("kept a copy that failed")
	}
	if err := os.WriteFile(packed, raw, 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := src.Page(ctx, past[0].ID, "", 20); err != nil {
		t.Errorf("repaired, it still fails: %v", err)
	}
}
