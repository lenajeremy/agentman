package daemon

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path"
	"strings"

	"github.com/lenajeremy/agentman/internal/protocol"
)

const (
	// maxUndoLines bounds each side of a change sent to be undone: a diff
	// hunk, not a file.
	maxUndoLines = 5000
	// maxUndoFile is the largest file a change is undone in.
	maxUndoFile = 8 << 20
)

// validateUndo checks a change sent to be undone for shape: a file in the
// session's folder, and lines of a hunk's size.
func validateUndo(req protocol.Request) error {
	if _, err := workspacePath(req.Path, false); err != nil {
		return fmt.Errorf("daemon: %w", err)
	}
	undo := req.Undo
	if undo == nil || undo.NewStart < 0 || len(undo.NewLines) > maxUndoLines || len(undo.OldLines) > maxUndoLines {
		return errors.New("daemon: that change can't be undone from here")
	}
	size := 0
	for _, line := range append(append([]string{}, undo.NewLines...), undo.OldLines...) {
		size += len(line) + 1
	}
	if size > maxUndoFile {
		return errors.New("daemon: that change is too large to undo from here")
	}
	return nil
}

// undoChange puts one change in a file back as it was, as the Mac's Review
// does: the lines the change made are replaced with the lines it replaced,
// when the file still has them where the change says. The file is read and
// written through the session folder's Root, so nothing outside it, and no
// link out of it, is touched; it keeps its permissions.
func (d *Daemon) undoChange(req protocol.Request) protocol.Event {
	fail := func(message string) protocol.Event {
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: message}
	}
	d.mu.Lock()
	session, known := d.sessions[req.SessionID]
	d.mu.Unlock()
	if !known || session.Cwd == "" {
		return fail("that session is no longer available")
	}
	rel, err := workspacePath(req.Path, false)
	if err != nil {
		return fail(err.Error())
	}
	root, err := os.OpenRoot(session.Cwd)
	if err != nil {
		return fail("the session directory is unavailable")
	}
	defer root.Close()
	if err := rejectWorkspaceSymlinks(root, rel, false); err != nil {
		return fail(err.Error())
	}
	info, err := root.Stat(rel)
	if err != nil || !info.Mode().IsRegular() {
		return fail("that file isn't there any more")
	}
	if info.Size() > maxUndoFile {
		return fail("that file is too large to change from here")
	}
	data, err := root.ReadFile(rel)
	if err != nil {
		return fail("that file couldn't be read")
	}
	written, ok := undoLines(string(data), *req.Undo)
	if !ok {
		return fail("that part of the file has changed since; undo it on the Mac")
	}
	// Beside the file, then over it: a reader never sees half a file.
	temp := path.Join(path.Dir(rel), "."+path.Base(rel)+".agentman-undo")
	file, err := root.OpenFile(temp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, info.Mode().Perm())
	if err != nil {
		return fail("that file couldn't be written")
	}
	_, err = file.WriteString(written)
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = root.Rename(temp, rel)
	}
	if err != nil {
		_ = root.Remove(temp)
		return fail("that file couldn't be written")
	}
	return protocol.Event{Type: protocol.EvtChangeUndone, SessionID: req.SessionID, Path: req.Path}
}

// undoLines is text with the change's new lines put back to its old ones,
// or false when text doesn't have the new lines where the change says.
func undoLines(text string, undo protocol.UndoChange) (string, bool) {
	ending := strings.HasSuffix(text, "\n")
	lines := strings.Split(text, "\n")
	if ending || text == "" {
		lines = lines[:len(lines)-1]
	}
	// A change that left no lines (only removals, at the file's end) is
	// put back after the line it follows.
	start := undo.NewStart - 1
	if len(undo.NewLines) == 0 {
		start = undo.NewStart
	}
	if start < 0 || start+len(undo.NewLines) > len(lines) {
		return "", false
	}
	for i, line := range undo.NewLines {
		if lines[start+i] != line {
			return "", false
		}
	}
	out := append(append(append([]string{}, lines[:start]...), undo.OldLines...), lines[start+len(undo.NewLines):]...)
	joined := strings.Join(out, "\n")
	if len(out) > 0 && (ending || text == "") {
		joined += "\n"
	}
	return joined, true
}

// undoFile discards all uncommitted changes to a single file in the session's
// working tree: removes untracked files safely through os.Root, and restores
// tracked files to HEAD via git checkout/reset.
func (d *Daemon) undoFile(ctx context.Context, req protocol.Request) protocol.Event {
	fail := func(message string) protocol.Event {
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: message}
	}
	d.mu.Lock()
	session, known := d.sessions[req.SessionID]
	d.mu.Unlock()
	if !known || session.Cwd == "" {
		return fail("that session is no longer available")
	}
	rel, err := workspacePath(req.Path, false)
	if err != nil {
		return fail(err.Error())
	}
	root, err := os.OpenRoot(session.Cwd)
	if err != nil {
		return fail("the session directory is unavailable")
	}
	defer root.Close()
	if err := rejectWorkspaceSymlinks(root, rel, true); err != nil {
		return fail(err.Error())
	}

	status, _, err := runGit(ctx, session.Cwd, "status", "--porcelain=v1", "--no-renames", "--", rel)
	if err != nil {
		return fail(err.Error())
	}
	trimmed := strings.TrimRight(status, "\r\n")
	if trimmed == "" {
		return protocol.Event{Type: protocol.EvtChangeUndone, SessionID: req.SessionID, Path: req.Path}
	}
	if strings.HasPrefix(trimmed, "?? ") {
		if err := root.Remove(rel); err != nil && !errors.Is(err, os.ErrNotExist) {
			return fail("that file couldn't be removed")
		}
		return protocol.Event{Type: protocol.EvtChangeUndone, SessionID: req.SessionID, Path: req.Path}
	}
	// Newly staged file not present in HEAD: unstage and remove.
	if strings.HasPrefix(trimmed, "A") {
		_, _, _ = runGit(ctx, session.Cwd, "reset", "HEAD", "--", rel)
		if err := root.Remove(rel); err != nil && !errors.Is(err, os.ErrNotExist) {
			return fail("that file couldn't be removed")
		}
		return protocol.Event{Type: protocol.EvtChangeUndone, SessionID: req.SessionID, Path: req.Path}
	}
	// Tracked file (modified, staged, or deleted): restore both index and worktree from HEAD.
	if _, _, err := runGit(ctx, session.Cwd, "checkout", "HEAD", "--", rel); err != nil {
		return fail("that file couldn't be reverted")
	}
	return protocol.Event{Type: protocol.EvtChangeUndone, SessionID: req.SessionID, Path: req.Path}
}
