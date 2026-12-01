package daemon

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

func TestUndoingAChangePutsItsLinesBack(t *testing.T) {
	for _, c := range []struct {
		name, text, want string
		undo             protocol.UndoChange
		ok               bool
	}{
		{"replaced lines", "a\nb\nNEW1\nNEW2\nc\n", "a\nb\nold\nc\n",
			protocol.UndoChange{NewStart: 2, NewLines: []string{"b", "NEW1", "NEW2", "c"}, OldLines: []string{"b", "old", "c"}}, true},
		{"an added line", "a\nadded\nb\n", "a\nb\n",
			protocol.UndoChange{NewStart: 1, NewLines: []string{"a", "added", "b"}, OldLines: []string{"a", "b"}}, true},
		{"lines removed at the end", "a\n", "a\ngone\n",
			protocol.UndoChange{NewStart: 1, NewLines: nil, OldLines: []string{"gone"}}, true},
		{"no newline at the end", "a\nNEW", "a\nold",
			protocol.UndoChange{NewStart: 1, NewLines: []string{"a", "NEW"}, OldLines: []string{"a", "old"}}, true},
		{"the file changed since", "a\nsomething else\nc\n", "",
			protocol.UndoChange{NewStart: 1, NewLines: []string{"a", "NEW", "c"}, OldLines: []string{"a", "old", "c"}}, false},
		{"past the end", "a\n", "",
			protocol.UndoChange{NewStart: 5, NewLines: []string{"x"}, OldLines: nil}, false},
	} {
		got, ok := undoLines(c.text, c.undo)
		if ok != c.ok || got != c.want {
			t.Errorf("%s: undoLines = %q, %v; want %q, %v", c.name, got, ok, c.want, c.ok)
		}
	}
}

func TestUndoChangeWritesOnlyInsideTheSessionsFolder(t *testing.T) {
	dir := t.TempDir()
	outside := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "page.html"), []byte("<a>\nnew\n</a>\n"), 0o640); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(outside, "secret.txt"), []byte("new\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(outside, "secret.txt"), filepath.Join(dir, "link.txt")); err != nil {
		t.Fatal(err)
	}
	d := New(source.NewRegistry(), nil)
	d.sessions = map[string]protocol.Session{"s": {ID: "s", Cwd: dir}}
	undo := &protocol.UndoChange{NewStart: 1, NewLines: []string{"<a>", "new", "</a>"}, OldLines: []string{"<a>", "old", "</a>"}}

	event := d.HandleFrom(context.Background(), "app-1", protocol.Request{Type: protocol.ReqUndoChange, SessionID: "s", Path: "page.html", Undo: undo})
	if event.Type != protocol.EvtChangeUndone {
		t.Fatalf("event = %+v", event)
	}
	data, _ := os.ReadFile(filepath.Join(dir, "page.html"))
	if string(data) != "<a>\nold\n</a>\n" {
		t.Fatalf("file = %q", data)
	}
	if info, _ := os.Stat(filepath.Join(dir, "page.html")); info.Mode().Perm() != 0o640 {
		t.Fatalf("mode = %v, want the file's own", info.Mode().Perm())
	}
	if _, err := os.Stat(filepath.Join(dir, ".page.html.agentman-undo")); !os.IsNotExist(err) {
		t.Fatal("the temporary file was left behind")
	}

	// Undone again, the file no longer has the change: refused, untouched.
	event = d.HandleFrom(context.Background(), "app-1", protocol.Request{Type: protocol.ReqUndoChange, SessionID: "s", Path: "page.html", Undo: undo})
	if event.Type != protocol.EvtError {
		t.Fatalf("a second undo = %+v", event)
	}

	for _, path := range []string{"link.txt", "../" + filepath.Base(outside) + "/secret.txt", "/etc/hosts", ".env"} {
		event = d.HandleFrom(context.Background(), "app-1", protocol.Request{Type: protocol.ReqUndoChange, SessionID: "s", Path: path,
			Undo: &protocol.UndoChange{NewStart: 1, NewLines: []string{"new"}, OldLines: []string{"pwned"}}})
		if event.Type != protocol.EvtError {
			t.Errorf("%s: undone outside the folder: %+v", path, event)
		}
	}
	if data, _ := os.ReadFile(filepath.Join(outside, "secret.txt")); string(data) != "new\n" {
		t.Fatalf("a file outside the folder was written: %q", data)
	}

	if event := d.HandleFrom(context.Background(), "app-1", protocol.Request{Type: protocol.ReqUndoChange, SessionID: "s", Path: "page.html"}); event.Type != protocol.EvtError {
		t.Fatalf("an undo with no change = %+v", event)
	}
}
