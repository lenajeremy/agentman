package daemon

import (
	"bytes"
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/secrets"
)

const (
	maxWorkspacePath    = 4096
	maxDirectoryEntries = 500
	maxTextFile         = 256 << 10
	maxGitOutput        = 256 << 10
)

// workspacePath accepts only relative paths beneath a session's cwd. Root.Open
// enforces the actual boundary, including symlinks; this also removes paths we
// never want to offer through a phone, even to a paired device.
func workspacePath(raw string, allowRoot bool) (string, error) {
	if raw == "" && allowRoot {
		return ".", nil
	}
	if len(raw) == 0 || len(raw) > maxWorkspacePath || strings.HasPrefix(raw, "/") ||
		strings.ContainsAny(raw, "\\\x00") {
		return "", errors.New("invalid workspace path")
	}
	parts := strings.Split(raw, "/")
	for _, part := range parts {
		if part == "" || part == ".." || part == "." || privatePart(part) {
			return "", errors.New("that path is not available in Agentman")
		}
	}
	return path.Join(parts...), nil
}

// privatePart reports whether one path segment must never leave the Mac.
//
// This used to be a blanket rule against anything beginning with a dot, with a
// short allowlist for the config files people wanted to see. It hid far more
// than it protected: .agents, .claude, .vscode, .config and every other dot
// folder an agent works in vanished — and the screen then reported no changes
// at all rather than admitting it had withheld some. A denylist of the names
// that genuinely carry credentials is both easier to reason about and honest
// about what it covers.
//
// Only a session's own directory is ever read, never a home directory, so the
// exposure this guards against is a credential committed inside a repo — a
// .env file, an .npmrc holding a token — and not ~/.ssh, which was never
// reachable from here.
func privatePart(part string) bool { return secrets.PrivatePart(part) }

func (d *Daemon) workspace(ctx context.Context, req protocol.Request) protocol.Event {
	d.mu.Lock()
	session, known := d.sessions[req.SessionID]
	d.mu.Unlock()
	if !known || session.Cwd == "" {
		return workspaceError(req, "that session is no longer available")
	}
	allowRoot := req.Type == protocol.ReqListFiles || req.Type == protocol.ReqListChanges
	rel, err := workspacePath(req.Path, allowRoot)
	if err != nil {
		return workspaceError(req, err.Error())
	}
	root, err := os.OpenRoot(session.Cwd)
	if err != nil {
		return workspaceError(req, "the session directory is unavailable")
	}
	defer root.Close()
	if err := rejectWorkspaceSymlinks(root, rel, req.Type == protocol.ReqFileDiff); err != nil {
		return workspaceError(req, err.Error())
	}
	if req.Type == protocol.ReqFileDiff {
		info, statErr := root.Stat(rel)
		if statErr == nil && !info.Mode().IsRegular() {
			return workspaceError(req, "choose a file to view its diff")
		}
		if statErr != nil && !errors.Is(statErr, os.ErrNotExist) {
			return workspaceError(req, statErr.Error())
		}
	}

	result := &protocol.WorkspaceResult{SessionID: req.SessionID, Path: req.Path}
	switch req.Type {
	case protocol.ReqListFiles:
		result.Kind = "directory"
		result.Entries, result.Truncated, result.Hidden, err = listWorkspace(root, rel)
	case protocol.ReqReadFile:
		result.Kind = "file"
		result.Text, result.Image, result.MIME, result.Source, result.Truncated, err = readWorkspace(root, rel)
	case protocol.ReqReadFileChunk:
		err = readWorkspaceChunk(root, rel, req.Offset, result)
	case protocol.ReqListChanges:
		result.Kind = "changes"
		if req.Scope == "branch" {
			result.Changes, result.Truncated, result.Hidden, result.BaseBranch, err = listBranchChanges(ctx, session.Cwd, root, rel)
		} else {
			result.Changes, result.Truncated, result.Hidden, err = listChanges(ctx, session.Cwd, root, rel)
		}
	case protocol.ReqFileDiff:
		result.Kind = "diff"
		if req.Scope == "branch" {
			result.Diff, result.Truncated, result.BaseBranch, result.FormattingHidden, err = branchFileDiffWithStats(ctx, session.Cwd, root, rel, req.IgnoreWhitespace)
		} else {
			result.Diff, result.Truncated, result.FormattingHidden, err = fileDiffWithStats(ctx, session.Cwd, root, rel, req.IgnoreWhitespace)
		}
	}
	if err != nil {
		return workspaceError(req, err.Error())
	}
	return protocol.Event{Type: protocol.EvtWorkspace, Workspace: result}
}

func rejectWorkspaceSymlinks(root *os.Root, rel string, allowMissing bool) error {
	if rel == "." {
		return nil
	}
	parts := strings.Split(rel, "/")
	for i := range parts {
		info, err := root.Lstat(path.Join(parts[:i+1]...))
		if err != nil {
			// A deleted file may have taken its parent directories with it.
			if allowMissing && errors.Is(err, os.ErrNotExist) {
				return nil
			}
			return err
		}
		if info.Mode()&os.ModeSymlink != 0 {
			return errors.New("symlink paths are unavailable")
		}
	}
	return nil
}

func workspaceError(req protocol.Request, message string) protocol.Event {
	return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: message}
}

func listWorkspace(root *os.Root, rel string) ([]protocol.WorkspaceEntry, bool, int, error) {
	f, err := root.Open(rel)
	if err != nil {
		return nil, false, 0, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return nil, false, 0, err
	}
	if !info.IsDir() {
		return nil, false, 0, errors.New("this path is not a folder")
	}
	entries := make([]protocol.WorkspaceEntry, 0, maxDirectoryEntries)
	truncated := false
	hidden := 0
	for scanned := 0; scanned < 5000; {
		items, readErr := f.ReadDir(128)
		if readErr != nil && readErr != io.EOF {
			return nil, false, 0, readErr
		}
		if len(items) == 0 {
			break
		}
		for _, item := range items {
			scanned++
			if privatePart(item.Name()) || item.Type()&os.ModeSymlink != 0 {
				hidden++
				continue
			}
			info, err := item.Info()
			if err != nil || (!info.IsDir() && !info.Mode().IsRegular()) {
				continue
			}
			entries = append(entries, protocol.WorkspaceEntry{Name: item.Name(), Directory: info.IsDir(), Size: info.Size()})
			if len(entries) == maxDirectoryEntries {
				truncated = true
				break
			}
		}
		if truncated || scanned >= 5000 {
			truncated = true
			break
		}
	}
	sort.Slice(entries, func(i, j int) bool {
		if entries[i].Directory != entries[j].Directory {
			return entries[i].Directory
		}
		return strings.ToLower(entries[i].Name) < strings.ToLower(entries[j].Name)
	})
	return entries, truncated, hidden, nil
}

// readableImages is what the app can display, in one place so the two readers
// that serve images cannot drift apart.
var readableImages = map[string]struct{}{
	"image/png":  {},
	"image/jpeg": {},
	"image/gif":  {},
	"image/webp": {},
}

// readWorkspace reads one file for display: text, or an image preview with a
// description of the file it was made from.
func readWorkspace(root *os.Root, rel string) (text, image, mime string, source *protocol.ImageSource, truncated bool, err error) {
	f, err := root.Open(rel)
	if err != nil {
		return "", "", "", nil, false, err
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil {
		return "", "", "", nil, false, err
	}
	return readDisplayable(f, info)
}

// readDisplayable reads one open file for display. Workspace files and agent
// artifacts both come through here, so they share one set of limits: the
// image preview, and the ceiling on text.
func readDisplayable(f *os.File, info os.FileInfo) (text, image, mime string, source *protocol.ImageSource, truncated bool, err error) {
	if !info.Mode().IsRegular() {
		return "", "", "", nil, false, errors.New("only regular files can be read")
	}
	var head [512]byte
	n, _ := f.Read(head[:])
	mime = http.DetectContentType(head[:n])
	_, _ = f.Seek(0, io.SeekStart)
	// A favicon: shown as the PNG of its largest picture. It goes without a
	// description of the file it was made from: the apps accept those only
	// for formats they can save, and drop the whole reply otherwise.
	if mime == "image/x-icon" || mime == "image/vnd.microsoft.icon" {
		if info.Size() > maxImageInput {
			return "", "", "", nil, false, errPreviewTooLarge
		}
		raw, err := io.ReadAll(io.LimitReader(f, maxImageInput+1))
		if err != nil {
			return "", "", "", nil, false, err
		}
		picture, err := iconPNG(raw)
		if err != nil {
			return "", "", "", nil, false, err
		}
		data, previewMime, _, err := previewImage(bytes.NewReader(picture), "image/png")
		if err != nil {
			return "", "", "", nil, false, err
		}
		return "", base64.StdEncoding.EncodeToString(data), previewMime, nil, false, nil
	}
	if _, previewable := readableImages[mime]; previewable {
		if info.Size() > maxImageInput {
			return "", "", "", nil, false, errPreviewTooLarge
		}
		data, previewMime, made, err := previewImage(f, mime)
		if err != nil {
			return "", "", "", nil, false, err
		}
		return "", base64.StdEncoding.EncodeToString(data), previewMime, &made, false, nil
	}
	if bytes.IndexByte(head[:n], 0) >= 0 {
		return "", "", "", nil, false, errors.New("binary file preview is unavailable")
	}
	data, readErr := io.ReadAll(io.LimitReader(f, maxTextFile+1))
	if readErr != nil {
		return "", "", "", nil, false, readErr
	}
	truncated = len(data) > maxTextFile
	if truncated {
		data = data[:maxTextFile]
		for len(data) > 0 && !utf8.Valid(data) {
			data = data[:len(data)-1]
		}
	}
	if !utf8.Valid(data) {
		return "", "", "", nil, false, errors.New("this file is not UTF-8 text")
	}
	return string(data), "", "text/plain", nil, truncated, nil
}

type boundedOutput struct {
	bytes.Buffer
	limit     int
	truncated bool
}

func (b *boundedOutput) Write(p []byte) (int, error) {
	if b.Len()+len(p) > b.limit {
		keep := max(0, b.limit-b.Len())
		_, _ = b.Buffer.Write(p[:keep])
		b.truncated = true
		return len(p), nil
	}
	return b.Buffer.Write(p)
}

func runGit(ctx context.Context, cwd string, args ...string) (string, bool, error) {
	ctx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, "git", append([]string{"--literal-pathspecs", "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", cwd}, args...)...)
	var out boundedOutput
	out.limit = maxGitOutput
	var stderr bytes.Buffer
	cmd.Stdout = &out
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		if ctx.Err() != nil {
			return "", false, errors.New("Git took too long")
		}
		if strings.Contains(stderr.String(), "not a git repository") {
			return "", false, errors.New("this directory is not a Git working tree")
		}
		return "", false, errors.New("Git is unavailable for this directory")
	}
	return out.String(), out.truncated, nil
}

func listChanges(ctx context.Context, cwd string, root *os.Root, rel string) ([]protocol.WorkspaceChange, bool, int, error) {
	prefix, _, err := runGit(ctx, cwd, "rev-parse", "--show-prefix")
	if err != nil {
		return nil, false, 0, err
	}
	text, truncated, err := runGit(ctx, cwd, "status", "--porcelain=v1", "--no-renames", "-z", "--untracked-files=all", "--", rel)
	if err != nil {
		return nil, false, 0, err
	}
	changes := []protocol.WorkspaceChange{}
	hidden := 0
	if truncated {
		text = text[:strings.LastIndex(text, "\x00")+1]
	}
	for _, item := range strings.Split(text, "\x00") {
		if len(item) < 4 {
			continue
		}
		rootName := item[3:]
		prefix = strings.TrimSpace(prefix)
		if prefix != "" && !strings.HasPrefix(rootName, prefix) {
			continue
		}
		name := strings.TrimPrefix(rootName, prefix)
		if filepath.IsAbs(name) {
			continue
		}
		if _, err := workspacePath(name, false); err != nil {
			hidden++
			continue
		}
		if err := rejectWorkspaceSymlinks(root, name, true); err != nil {
			hidden++
			continue
		}
		changes = append(changes, protocol.WorkspaceChange{Path: name, Status: item[:2], Category: classifyChangePath(name)})
		if len(changes) >= maxDirectoryEntries {
			truncated = true
			break
		}
	}
	addLineCounts(ctx, cwd, root, rel, changes)
	return changes, truncated, hidden, nil
}

// addLineCounts fills in each change's added/removed lines.
//
// Two sources, because git has no single one: `diff --numstat` covers tracked
// files but says nothing about untracked ones, which are exactly the files a
// reviewer most wants sized. An untracked file is entirely new, so every line
// in it counts as added, read back through the same Root that guards every
// other read here.
func addLineCounts(ctx context.Context, cwd string, root *os.Root, rel string, changes []protocol.WorkspaceChange) {
	if len(changes) == 0 {
		return
	}
	// One call for every tracked file rather than one per file: a status with
	// hundreds of entries would otherwise mean hundreds of git processes.
	// HEAD may not exist yet in a fresh repository, where everything is
	// untracked anyway and the fallback below covers it.
	byPath := map[string]protocol.WorkspaceChange{}
	if text, _, err := runGit(ctx, cwd, "diff", "--numstat", "--no-renames", "HEAD", "--", rel); err == nil {
		for _, line := range strings.Split(text, "\n") {
			fields := strings.Split(strings.TrimSpace(line), "\t")
			if len(fields) != 3 {
				continue
			}
			// git writes "-" for a binary file, where a line count is
			// meaningless rather than zero.
			added, addErr := strconv.Atoi(fields[0])
			removed, removeErr := strconv.Atoi(fields[1])
			if addErr != nil || removeErr != nil {
				continue
			}
			byPath[fields[2]] = protocol.WorkspaceChange{Added: added, Removed: removed}
		}
	}

	prefix, _, _ := runGit(ctx, cwd, "rev-parse", "--show-prefix")
	prefix = strings.TrimSpace(prefix)
	for i := range changes {
		if counts, ok := byPath[prefix+changes[i].Path]; ok {
			changes[i].Added = counts.Added
			changes[i].Removed = counts.Removed
			continue
		}
		if strings.HasPrefix(changes[i].Status, "??") {
			changes[i].Added = countLines(root, changes[i].Path)
		}
	}
}

// countLines reports the lines in an untracked file, bounded by the same
// ceiling as a text preview so a huge or binary file cannot be read whole
// just to put a number beside its name.
func countLines(root *os.Root, rel string) int {
	f, err := root.Open(rel)
	if err != nil {
		return 0
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxTextFile))
	if err != nil || !utf8.Valid(data) {
		return 0
	}
	if len(data) == 0 {
		return 0
	}
	lines := bytes.Count(data, []byte("\n"))
	if !bytes.HasSuffix(data, []byte("\n")) {
		lines++
	}
	return lines
}

func fileDiff(ctx context.Context, cwd string, root *os.Root, rel string, ignoreWhitespace bool) (string, bool, error) {
	diff, truncated, _, err := fileDiffWithStats(ctx, cwd, root, rel, ignoreWhitespace)
	return diff, truncated, err
}

func fileDiffWithStats(ctx context.Context, cwd string, root *os.Root, rel string, ignoreWhitespace bool) (string, bool, int, error) {
	status, _, err := runGit(ctx, cwd, "status", "--porcelain=v1", "--no-renames", "--", rel)
	if err != nil {
		return "", false, 0, err
	}
	if strings.HasPrefix(status, "?? ") {
		diff, truncated, err := untrackedFileDiff(root, rel)
		return diff, truncated, 0, err
	}
	base := "HEAD"
	if _, _, err := runGit(ctx, cwd, "rev-parse", "--verify", "HEAD"); err != nil {
		// Before the first commit, compare against Git's empty tree. This also
		// includes edits made after a file was staged.
		emptyTree, _, hashErr := runGit(ctx, cwd, "hash-object", "-t", "tree", "--stdin")
		if hashErr != nil {
			return "", false, 0, hashErr
		}
		base = strings.TrimSpace(emptyTree)
	}
	args := []string{"diff", "--no-ext-diff", "--no-textconv"}
	if ignoreWhitespace {
		args = append(args, "-w", "--ignore-blank-lines")
	}
	text, truncated, err := runGit(ctx, cwd, append(args, base, "--", rel)...)
	if err != nil {
		return "", false, 0, err
	}
	var hidden int
	if ignoreWhitespace && !truncated {
		hidden = hiddenFormattingDelta(ctx, cwd, base, rel, text)
	}
	return text, truncated, hidden, nil
}

// countDiffChangedLines counts added and removed lines inside unified diff hunks.
func countDiffChangedLines(diff string) int {
	inHunk := false
	total := 0
	for _, line := range strings.Split(diff, "\n") {
		if strings.HasPrefix(line, "@@ ") {
			inHunk = true
			continue
		}
		if !inHunk || len(line) == 0 {
			continue
		}
		if (line[0] == '+' && !strings.HasPrefix(line, "+++")) ||
			(line[0] == '-' && !strings.HasPrefix(line, "---")) {
			total++
		}
	}
	return total
}

// hiddenFormattingDelta computes how many changed lines were hidden by
// whitespace/blank-line filtering compared to the raw git numstat for rel.
func hiddenFormattingDelta(ctx context.Context, cwd, base, rel, filteredDiff string) int {
	out, _, err := runGit(ctx, cwd, "diff", "--numstat", "--no-ext-diff", "--no-textconv", base, "--", rel)
	if err != nil {
		return 0
	}
	rawChanged := 0
	for _, line := range strings.Split(strings.TrimSpace(out), "\n") {
		fields := strings.Split(line, "\t")
		if len(fields) < 3 {
			continue
		}
		a, errA := strconv.Atoi(fields[0])
		r, errR := strconv.Atoi(fields[1])
		if errA == nil && errR == nil {
			rawChanged += a + r
		}
	}
	delta := rawChanged - countDiffChangedLines(filteredDiff)
	if delta < 0 {
		return 0
	}
	return delta
}

func untrackedFileDiff(root *os.Root, rel string) (string, bool, error) {
	text, image, _, _, truncated, err := readWorkspace(root, rel)
	if err != nil {
		return "", false, err
	}
	if image != "" {
		return "Binary image (new file)", false, nil
	}
	// Built before the header is written, because the header has to state
	// how many lines follow and truncation can change that. The header's
	// room is set aside first: the whole diff, header included, has to fit
	// the app's limit, or the app drops the reply.
	preamble := "--- /dev/null\n+++ b/" + rel + "\n"
	headerRoom := len(preamble) + len("@@ -0,0 +1, @@\n") + 20 + 1 // count digits, final newline
	var added []string
	size := 0
	for _, line := range strings.SplitAfter(text, "\n") {
		if line == "" {
			continue
		}
		if headerRoom+size+len(line)+1 > maxGitOutput {
			truncated = true
			break
		}
		size += len(line) + 1
		added = append(added, "+"+line)
	}

	var diff strings.Builder
	diff.WriteString(preamble)
	// A hunk header, which real git emits and the app requires: it drops
	// everything before the first @@ as preamble, so a new file's diff
	// arrived complete and was parsed down to nothing, and the screen then
	// reported there were no changes to show.
	fmt.Fprintf(&diff, "@@ -0,0 +1,%d @@\n", len(added))
	for _, line := range added {
		diff.WriteString(line)
	}
	if !strings.HasSuffix(diff.String(), "\n") {
		diff.WriteString("\n")
	}
	return diff.String(), truncated, nil
}

// resolveBranchBase finds the merge-base commit between HEAD and the
// repository's default branch (e.g. main or origin/main) along with the base
// branch name for display. Returns empty mergeBase when HEAD does not exist
// yet (a fresh repo with no commits).
func resolveBranchBase(ctx context.Context, cwd string) (mergeBase, baseBranch string, err error) {
	if _, _, err := runGit(ctx, cwd, "rev-parse", "--git-dir"); err != nil {
		return "", "", err
	}
	if _, _, headErr := runGit(ctx, cwd, "rev-parse", "--verify", "--quiet", "HEAD"); headErr != nil {
		return "", "", nil
	}

	var remote, defaultBranch, currentBranch string
	if head, _, err := runGit(ctx, cwd, "symbolic-ref", "--quiet", "--short", "HEAD"); err == nil {
		currentBranch = strings.TrimSpace(head)
	}
	if remotes, _, err := runGit(ctx, cwd, "remote"); err == nil {
		for _, name := range strings.Fields(remotes) {
			if remote == "" || name == "origin" {
				remote = name
			}
		}
	}
	if remote != "" {
		if ref, _, err := runGit(ctx, cwd, "symbolic-ref", "--quiet", "--short", "refs/remotes/"+remote+"/HEAD"); err == nil {
			defaultBranch = strings.TrimPrefix(strings.TrimSpace(ref), remote+"/")
		}
	}
	if defaultBranch == "" {
		for _, name := range []string{"main", "master"} {
			if _, _, err := runGit(ctx, cwd, "rev-parse", "--verify", "--quiet", "refs/heads/"+name); err == nil {
				defaultBranch = name
				break
			}
		}
	}
	if defaultBranch == "" {
		return "HEAD", "", nil
	}

	localRef := "refs/heads/" + defaultBranch
	remoteRef := ""
	if remote != "" {
		candidate := "refs/remotes/" + remote + "/" + defaultBranch
		if _, _, err := runGit(ctx, cwd, "rev-parse", "--verify", "--quiet", candidate); err == nil {
			remoteRef = candidate
		}
	}
	hasLocal := false
	if _, _, err := runGit(ctx, cwd, "rev-parse", "--verify", "--quiet", localRef); err == nil {
		hasLocal = true
	}

	mergeBaseOf := func(ref string) string {
		if ref == "" {
			return ""
		}
		out, _, err := runGit(ctx, cwd, "merge-base", "HEAD", ref)
		if err != nil {
			return ""
		}
		return strings.TrimSpace(out)
	}

	if currentBranch == defaultBranch {
		if mb := mergeBaseOf(remoteRef); mb != "" {
			return mb, remote + "/" + defaultBranch, nil
		}
		return "HEAD", defaultBranch, nil
	}

	var mbLocal, mbRemote string
	if hasLocal {
		mbLocal = mergeBaseOf(localRef)
	}
	if remoteRef != "" {
		mbRemote = mergeBaseOf(remoteRef)
	}
	switch {
	case mbLocal != "" && mbRemote != "":
		if mbLocal != mbRemote {
			if _, _, err := runGit(ctx, cwd, "merge-base", "--is-ancestor", mbRemote, mbLocal); err == nil {
				return mbLocal, defaultBranch, nil
			}
		}
		return mbRemote, defaultBranch, nil
	case mbRemote != "":
		return mbRemote, defaultBranch, nil
	case mbLocal != "":
		return mbLocal, defaultBranch, nil
	default:
		return "HEAD", defaultBranch, nil
	}
}

// listBranchChanges lists every file changed between the branch's merge-base
// and the current working tree (committed + staged + unstaged + untracked).
func listBranchChanges(ctx context.Context, cwd string, root *os.Root, rel string) ([]protocol.WorkspaceChange, bool, int, string, error) {
	if _, _, err := runGit(ctx, cwd, "rev-parse", "--show-prefix"); err != nil {
		return nil, false, 0, "", err
	}

	mergeBase, baseBranch, err := resolveBranchBase(ctx, cwd)
	if err != nil {
		return nil, false, 0, "", err
	}
	if mergeBase == "" {
		changes, truncated, hidden, listErr := listChanges(ctx, cwd, root, rel)
		return changes, truncated, hidden, baseBranch, listErr
	}

	raw, truncated, err := runGit(ctx, cwd, "diff", "--raw", "-z", "--no-renames", "--relative", "--no-abbrev",
		"--no-color", "--no-ext-diff", "--no-textconv", mergeBase, "--", rel)
	if err != nil {
		return nil, false, 0, baseBranch, err
	}
	counts := map[string][2]int{}
	if numstat, _, err := runGit(ctx, cwd, "diff", "--numstat", "-z", "--no-renames", "--relative",
		"--no-color", "--no-ext-diff", "--no-textconv", mergeBase, "--", rel); err == nil {
		for _, item := range strings.Split(numstat, "\x00") {
			fields := strings.SplitN(item, "\t", 3)
			if len(fields) != 3 {
				continue
			}
			added, addErr := strconv.Atoi(fields[0])
			removed, removeErr := strconv.Atoi(fields[1])
			if addErr == nil && removeErr == nil {
				counts[fields[2]] = [2]int{added, removed}
			}
		}
	}

	changes := []protocol.WorkspaceChange{}
	seen := map[string]bool{}
	hidden := 0
	items := strings.Split(raw, "\x00")
	if truncated && len(items) > 0 {
		items = items[:len(items)-1]
	}
	for i := 0; i+1 < len(items); i += 2 {
		meta, name := items[i], items[i+1]
		fields := strings.Fields(strings.TrimPrefix(meta, ":"))
		if len(fields) != 5 {
			continue
		}
		symlink := fields[0] == "120000" || fields[1] == "120000"
		if _, err := workspacePath(name, false); err != nil || symlink {
			hidden++
			continue
		}
		if err := rejectWorkspaceSymlinks(root, name, true); err != nil {
			hidden++
			continue
		}
		change := protocol.WorkspaceChange{Path: name, Status: fields[4][:1], Category: classifyChangePath(name)}
		if count, ok := counts[name]; ok {
			change.Added, change.Removed = count[0], count[1]
		}
		changes = append(changes, change)
		seen[name] = true
		if len(changes) >= maxDirectoryEntries {
			truncated = true
			break
		}
	}

	// Include untracked files, which `git diff <mergeBase>` omits.
	if !truncated {
		if untracked, uTrunc, uErr := runGit(ctx, cwd, "ls-files", "--others", "--exclude-standard", "-z", "--", rel); uErr == nil {
			if uTrunc {
				untracked = untracked[:strings.LastIndex(untracked, "\x00")+1]
			}
			for _, item := range strings.Split(untracked, "\x00") {
				name := item
				if name == "" || seen[name] || filepath.IsAbs(name) {
					continue
				}
				if _, err := workspacePath(name, false); err != nil {
					hidden++
					continue
				}
				if err := rejectWorkspaceSymlinks(root, name, true); err != nil {
					hidden++
					continue
				}
				changes = append(changes, protocol.WorkspaceChange{
					Path:     name,
					Status:   "??",
					Category: classifyChangePath(name),
					Added:    countLines(root, name),
				})
				seen[name] = true
				if len(changes) >= maxDirectoryEntries {
					truncated = true
					break
				}
			}
		}
	}
	return changes, truncated, hidden, baseBranch, nil
}

// branchFileDiff returns the unified diff for rel between the branch's
// merge-base and the current working tree (or a synthetic add diff if untracked).
func branchFileDiff(ctx context.Context, cwd string, root *os.Root, rel string, ignoreWhitespace bool) (string, bool, string, error) {
	diff, truncated, baseBranch, _, err := branchFileDiffWithStats(ctx, cwd, root, rel, ignoreWhitespace)
	return diff, truncated, baseBranch, err
}

func branchFileDiffWithStats(ctx context.Context, cwd string, root *os.Root, rel string, ignoreWhitespace bool) (string, bool, string, int, error) {
	mergeBase, baseBranch, err := resolveBranchBase(ctx, cwd)
	if err != nil {
		return "", false, "", 0, err
	}
	if mergeBase == "" {
		diff, truncated, hidden, diffErr := fileDiffWithStats(ctx, cwd, root, rel, ignoreWhitespace)
		return diff, truncated, baseBranch, hidden, diffErr
	}
	status, _, err := runGit(ctx, cwd, "status", "--porcelain=v1", "--no-renames", "--", rel)
	if err != nil {
		return "", false, baseBranch, 0, err
	}
	if strings.HasPrefix(status, "?? ") {
		diff, truncated, diffErr := untrackedFileDiff(root, rel)
		return diff, truncated, baseBranch, 0, diffErr
	}
	args := []string{"diff", "--no-ext-diff", "--no-textconv"}
	if ignoreWhitespace {
		args = append(args, "-w", "--ignore-blank-lines")
	}
	text, truncated, err := runGit(ctx, cwd, append(args, mergeBase, "--", rel)...)
	if err != nil {
		return "", false, baseBranch, 0, err
	}
	var hidden int
	if ignoreWhitespace && !truncated {
		hidden = hiddenFormattingDelta(ctx, cwd, mergeBase, rel, text)
	}
	return text, truncated, baseBranch, hidden, nil
}
