package source

import (
	"bufio"
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// gitCheckoutInfo walks up from dir to find the enclosing git checkout root
// and its shared git common directory. All worktrees of one repository return
// the same commonDir and distinct checkoutRoots.
func gitCheckoutInfo(dir string) (checkoutRoot, commonDir string) {
	if dir == "" || !filepath.IsAbs(dir) {
		return "", ""
	}
	current := filepath.Clean(dir)
	for {
		gitPath := filepath.Join(current, ".git")
		if info, err := os.Lstat(gitPath); err == nil {
			if info.IsDir() {
				return current, realPathOrClean(gitPath)
			}
			if info.Mode().IsRegular() {
				return current, worktreeCommonDir(current, gitPath)
			}
		}
		parent := filepath.Dir(current)
		if parent == current {
			return "", ""
		}
		current = parent
	}
}

func worktreeCommonDir(checkout, gitFile string) string {
	f, err := os.Open(gitFile)
	if err != nil {
		return ""
	}
	defer f.Close()
	line, _ := bufio.NewReader(f).ReadString('\n')
	gitdir, ok := strings.CutPrefix(strings.TrimSpace(line), "gitdir:")
	if !ok {
		return ""
	}
	gitdir = strings.TrimSpace(gitdir)
	if gitdir == "" {
		return ""
	}
	if !filepath.IsAbs(gitdir) {
		gitdir = filepath.Join(checkout, gitdir)
	}
	gitdir = filepath.Clean(gitdir)
	if filepath.Base(filepath.Dir(gitdir)) == "worktrees" {
		return realPathOrClean(filepath.Dir(filepath.Dir(gitdir)))
	}
	return realPathOrClean(gitdir)
}

func realPathOrClean(p string) string {
	if resolved, err := filepath.EvalSymlinks(p); err == nil {
		return resolved
	}
	return filepath.Clean(p)
}

// targetDirOf resolves a file or directory path from a tool call to the
// nearest existing directory on disk (the path itself if it is a directory, or
// its parent directory for a file).
func targetDirOf(baseCwd, raw string) string {
	raw = strings.TrimSpace(strings.Trim(raw, `"'`))
	if raw == "" || strings.ContainsAny(raw, "\x00\n\r") {
		return ""
	}
	if !filepath.IsAbs(raw) {
		if baseCwd == "" || !filepath.IsAbs(baseCwd) {
			return ""
		}
		raw = filepath.Join(baseCwd, raw)
	}
	raw = filepath.Clean(raw)
	if info, err := os.Stat(raw); err == nil {
		if info.IsDir() {
			return raw
		}
		return filepath.Dir(raw)
	}
	parent := filepath.Dir(raw)
	if dirExists(parent) {
		return parent
	}
	return ""
}

type worktreeMatchKind int

const (
	worktreeOutsideRepo worktreeMatchKind = iota
	worktreeSameCheckout
	worktreeSibling
)

// IsLinkedWorktreeOfMain reports whether candidate sits inside a linked git
// worktree of the repository whose main checkout contains base. Used to prevent
// hooks reporting a process's launch directory (the main checkout) from
// clobbering a session actively working in a sibling worktree.
func IsLinkedWorktreeOfMain(candidate, base string) bool {
	if candidate == "" || base == "" || sameDirectory(candidate, base) {
		return false
	}
	candCheckout, candCommon := gitCheckoutInfo(candidate)
	baseCheckout, baseCommon := gitCheckoutInfo(base)
	if candCommon == "" || candCommon != baseCommon || sameDirectory(candCheckout, baseCheckout) {
		return false
	}
	candGit, err := os.Lstat(filepath.Join(candCheckout, ".git"))
	if err != nil || !candGit.Mode().IsRegular() {
		return false
	}
	baseGit, err := os.Lstat(filepath.Join(baseCheckout, ".git"))
	return err == nil && baseGit.IsDir()
}

// classifyWorktreeTarget compares targetPath against baseCwd's git checkout.
// Only paths inside another worktree of the exact same repository return
// worktreeSibling.
func classifyWorktreeTarget(baseCheckout, baseCommon, baseCwd, targetPath string) (worktreeMatchKind, string) {
	if baseCommon == "" {
		return worktreeOutsideRepo, ""
	}
	dir := targetDirOf(baseCwd, targetPath)
	if dir == "" {
		return worktreeOutsideRepo, ""
	}
	checkout, common := gitCheckoutInfo(dir)
	if common == "" || common != baseCommon {
		return worktreeOutsideRepo, ""
	}
	if sameDirectory(checkout, baseCheckout) {
		return worktreeSameCheckout, checkout
	}
	return worktreeSibling, checkout
}

// extractWorktreeShellPath inspects a shell command for an explicit worktree
// directory: `git worktree add ... <path>`, `git -C <path> <mutating-cmd>`, or
// `cd <path>`. Returns the last target path found in the command.
func extractWorktreeShellPath(baseCwd, command string) string {
	if command == "" {
		return ""
	}
	// Check segments split on common shell command separators.
	segments := splitShellSegments(command)
	var best string
	for _, seg := range segments {
		tokens := splitShellWords(seg)
		if len(tokens) < 2 {
			continue
		}
		switch tokens[0] {
		case "cd", "pushd":
			target := shellTargetPath(tokens[1])
			if target != "" && target != "-" {
				best = target
			}
		case "git":
			if p := parseGitShellTarget(tokens[1:]); p != "" {
				best = p
			}
		}
	}
	if best == "" {
		return ""
	}
	if !filepath.IsAbs(best) && baseCwd != "" {
		return filepath.Clean(filepath.Join(baseCwd, best))
	}
	return filepath.Clean(best)
}

func splitShellSegments(command string) []string {
	var out []string
	var cur strings.Builder
	var quote byte
	escaped := false
	flush := func() {
		if s := strings.TrimSpace(cur.String()); s != "" {
			out = append(out, s)
		}
		cur.Reset()
	}
	for i := 0; i < len(command); i++ {
		c := command[i]
		if escaped {
			cur.WriteByte(c)
			escaped = false
			continue
		}
		if c == '\\' && quote != '\'' {
			cur.WriteByte(c)
			escaped = true
			continue
		}
		if quote != 0 {
			if c == quote {
				quote = 0
			}
			cur.WriteByte(c)
			continue
		}
		if c == '\'' || c == '"' {
			quote = c
			cur.WriteByte(c)
			continue
		}
		if c == ';' || c == '\n' {
			flush()
			continue
		}
		if (c == '&' || c == '|') && i+1 < len(command) && command[i+1] == c {
			flush()
			i++
			continue
		}
		cur.WriteByte(c)
	}
	flush()
	return out
}

func splitShellWords(segment string) []string {
	var words []string
	var cur strings.Builder
	var quote byte
	escaped := false
	inWord := false
	for i := 0; i < len(segment); i++ {
		c := segment[i]
		if escaped {
			cur.WriteByte(c)
			escaped = false
			inWord = true
			continue
		}
		if c == '\\' && quote != '\'' {
			escaped = true
			inWord = true
			continue
		}
		if quote != 0 {
			if c == quote {
				quote = 0
			} else {
				cur.WriteByte(c)
			}
			inWord = true
			continue
		}
		if c == '\'' || c == '"' {
			quote = c
			inWord = true
			continue
		}
		if c == ' ' || c == '\t' {
			if inWord {
				words = append(words, cur.String())
				cur.Reset()
				inWord = false
			}
			continue
		}
		cur.WriteByte(c)
		inWord = true
	}
	if inWord {
		words = append(words, cur.String())
	}
	return words
}

func shellTargetPath(token string) string {
	if token == "" || strings.HasPrefix(token, "-") || strings.Contains(token, "$") || strings.Contains(token, "`") {
		return ""
	}
	if strings.HasPrefix(token, "~/") {
		if home, err := os.UserHomeDir(); err == nil {
			return filepath.Join(home, token[2:])
		}
	}
	return token
}

// parseGitShellTarget extracts a worktree path from `git worktree add` or a
// mutating `git -C <path> <subcmd>` command. Read-only `git -C <path> status`
// / `log` / `diff` are deliberately ignored so inspecting another worktree
// does not hijack the agent's working directory.
func parseGitShellTarget(args []string) string {
	var gitDir string
	i := 0
	for i < len(args) {
		arg := args[i]
		switch {
		case arg == "-C" && i+1 < len(args):
			gitDir = shellTargetPath(args[i+1])
			i += 2
		case strings.HasPrefix(arg, "-C") && len(arg) > 2:
			gitDir = shellTargetPath(arg[2:])
			i++
		case arg == "-c" && i+1 < len(args):
			i += 2
		case strings.HasPrefix(arg, "-"):
			i++
		default:
			goto subcmd
		}
	}
	return ""

subcmd:
	if i >= len(args) {
		return ""
	}
	sub := args[i]
	if sub == "worktree" && i+2 < len(args) && args[i+1] == "add" {
		if p := parseGitWorktreeAddPath(args[i+2:]); p != "" {
			if !filepath.IsAbs(p) && gitDir != "" {
				return filepath.Join(gitDir, p)
			}
			return p
		}
		return ""
	}
	if gitDir == "" {
		return ""
	}
	switch sub {
	case "add", "commit", "checkout", "switch", "merge", "rebase", "cherry-pick",
		"reset", "stash", "apply", "am", "mv", "rm", "restore", "pull", "push":
		return gitDir
	}
	return ""
}

func parseGitWorktreeAddPath(args []string) string {
	for i := 0; i < len(args); i++ {
		arg := args[i]
		switch arg {
		case "--":
			if i+1 < len(args) {
				return shellTargetPath(args[i+1])
			}
			return ""
		case "-b", "-B", "--reason", "--orphan":
			i++ // skip flag value
		default:
			if strings.HasPrefix(arg, "-") {
				continue
			}
			return shellTargetPath(arg)
		}
	}
	return ""
}

// claudeTranscriptLiveCwd returns the live working directory from a Claude Code
// transcript: first the newest non-sidechain record's `cwd`, and if that
// matches baseCwd, the newest sibling-worktree edit/worktree command target.
func claudeTranscriptLiveCwd(path, baseCwd string) string {
	info, err := os.Stat(path)
	if err != nil {
		return ""
	}
	minOffset := max(info.Size()-cwdMaxScanBytes, 0)
	return claudeTranscriptLiveCwdRange(path, baseCwd, minOffset, info.Size(), cwdScanResult{}).cwd
}

func claudeTranscriptLiveCwdRange(path, baseCwd string, minOffset, endOffset int64, prev cwdScanResult) cwdScanResult {
	baseCheckout, baseCommon := gitCheckoutInfo(baseCwd)
	var explicitCwd string
	var worktreeCwd string
	worktreeSettled := false

	scanFileRangeReverse(path, minOffset, endOffset, func(line []byte) bool {
		if bytes.Contains(line, []byte(`"isSidechain":true`)) || bytes.Contains(line, []byte(`"isSidechain": true`)) {
			return false
		}
		var rec struct {
			Type        string `json:"type"`
			Cwd         string `json:"cwd"`
			IsSidechain bool   `json:"isSidechain"`
			Message     struct {
				Content json.RawMessage `json:"content"`
			} `json:"message"`
		}
		if json.Unmarshal(line, &rec) != nil || rec.IsSidechain {
			return false
		}
		if explicitCwd == "" && rec.Cwd != "" && dirExists(rec.Cwd) {
			explicitCwd = filepath.Clean(rec.Cwd)
			// If Claude's own live cwd moved away from launch cwd, trust it.
			if baseCwd == "" || !sameDirectory(explicitCwd, baseCwd) {
				return true
			}
		}
		if !worktreeSettled && baseCommon != "" && rec.Type == "assistant" && len(rec.Message.Content) > 0 {
			var blocks []struct {
				Type  string          `json:"type"`
				Name  string          `json:"name"`
				Input json.RawMessage `json:"input"`
			}
			if json.Unmarshal(rec.Message.Content, &blocks) == nil {
				for i := len(blocks) - 1; i >= 0; i-- {
					b := blocks[i]
					if b.Type != "tool_use" {
						continue
					}
					target := claudeToolWorktreeTarget(baseCwd, b.Name, b.Input)
					if target == "" {
						continue
					}
					kind, checkout := classifyWorktreeTarget(baseCheckout, baseCommon, baseCwd, target)
					switch kind {
					case worktreeSibling:
						worktreeCwd = checkout
						worktreeSettled = true
					case worktreeSameCheckout:
						worktreeSettled = true
					}
					if worktreeSettled {
						break
					}
				}
			}
		}
		return explicitCwd != "" && (baseCommon == "" || worktreeSettled)
	})

	if explicitCwd != "" && (baseCwd == "" || !sameDirectory(explicitCwd, baseCwd)) {
		return cwdScanResult{cwd: explicitCwd, decided: true, viaExplicitCwd: true}
	}
	if worktreeSettled {
		return cwdScanResult{cwd: worktreeCwd, decided: true}
	}
	// If the previous cwd came from Claude's own explicit `cwd` field
	// (EnterWorktree / cd) and newer records report back at baseCwd, honour the
	// return (ExitWorktree). If it came from sibling-worktree edits while
	// rec.Cwd stayed at baseCwd, neutral turns with rec.Cwd == baseCwd must
	// not clear the active worktree.
	if prev.viaExplicitCwd && explicitCwd != "" {
		return cwdScanResult{cwd: "", decided: true}
	}
	return cwdScanResult{}
}

func claudeToolWorktreeTarget(baseCwd, name string, raw json.RawMessage) string {
	if len(raw) == 0 {
		return ""
	}
	switch name {
	case "Edit", "Write", "MultiEdit", "NotebookEdit":
		var in struct {
			FilePath     string `json:"file_path"`
			NotebookPath string `json:"notebook_path"`
		}
		if json.Unmarshal(raw, &in) == nil {
			if in.FilePath != "" {
				return in.FilePath
			}
			return in.NotebookPath
		}
	case "Bash":
		var in struct {
			Command string `json:"command"`
		}
		if json.Unmarshal(raw, &in) == nil {
			return extractWorktreeShellPath(baseCwd, in.Command)
		}
	}
	return ""
}

// codexTranscriptLiveCwd returns the live working directory from a Codex
// rollout: newest turn_context.payload.cwd, falling back to sibling
// worktree targets in FileChange / CommandExecution / function_call records.
func codexTranscriptLiveCwd(path, baseCwd string) string {
	info, err := os.Stat(path)
	if err != nil {
		return ""
	}
	minOffset := max(info.Size()-cwdMaxScanBytes, 0)
	return codexTranscriptLiveCwdRange(path, baseCwd, minOffset, info.Size(), cwdScanResult{}).cwd
}

func codexTranscriptLiveCwdRange(path, baseCwd string, minOffset, endOffset int64, prev cwdScanResult) cwdScanResult {
	baseCheckout, baseCommon := gitCheckoutInfo(baseCwd)
	var turnCwd string
	var worktreeCwd string
	worktreeSettled := false

	scanFileRangeReverse(path, minOffset, endOffset, func(line []byte) bool {
		var rec struct {
			Type    string `json:"type"`
			Payload struct {
				Type      string `json:"type"`
				Cwd       string `json:"cwd"`
				Name      string `json:"name"`
				Arguments string `json:"arguments"`
				Item      *struct {
					Type    string                     `json:"type"`
					Cwd     string                     `json:"cwd"`
					Command []string                   `json:"command"`
					Changes map[string]json.RawMessage `json:"changes"`
				} `json:"item"`
			} `json:"payload"`
		}
		if json.Unmarshal(line, &rec) != nil {
			return false
		}
		if turnCwd == "" && rec.Type == "turn_context" && rec.Payload.Cwd != "" && dirExists(rec.Payload.Cwd) {
			turnCwd = filepath.Clean(rec.Payload.Cwd)
			if baseCwd == "" || !sameDirectory(turnCwd, baseCwd) {
				return true
			}
		}
		if !worktreeSettled && baseCommon != "" {
			targets := codexLineWorktreeTargets(baseCwd, rec.Type, rec.Payload.Type, rec.Payload.Name, rec.Payload.Arguments, rec.Payload.Item)
			for _, target := range targets {
				kind, checkout := classifyWorktreeTarget(baseCheckout, baseCommon, baseCwd, target)
				switch kind {
				case worktreeSibling:
					worktreeCwd = checkout
					worktreeSettled = true
				case worktreeSameCheckout:
					worktreeSettled = true
				}
				if worktreeSettled {
					break
				}
			}
		}
		return turnCwd != "" && (baseCommon == "" || worktreeSettled)
	})

	if turnCwd != "" && (baseCwd == "" || !sameDirectory(turnCwd, baseCwd)) {
		return cwdScanResult{cwd: turnCwd, decided: true, viaExplicitCwd: true}
	}
	if worktreeSettled {
		return cwdScanResult{cwd: worktreeCwd, decided: true}
	}
	if prev.viaExplicitCwd && turnCwd != "" {
		return cwdScanResult{cwd: "", decided: true}
	}
	return cwdScanResult{}
}

func codexLineWorktreeTargets(baseCwd, recType, payloadType, fnName, fnArgs string, item *struct {
	Type    string                     `json:"type"`
	Cwd     string                     `json:"cwd"`
	Command []string                   `json:"command"`
	Changes map[string]json.RawMessage `json:"changes"`
}) []string {
	if recType == "event_msg" && payloadType == "item_completed" && item != nil {
		switch item.Type {
		case "FileChange":
			var out []string
			for p := range item.Changes {
				out = append(out, p)
			}
			return out
		case "CommandExecution":
			if item.Cwd != "" {
				var out []string
				if p := extractWorktreeShellPath(item.Cwd, strings.Join(item.Command, " ")); p != "" {
					out = append(out, p)
				}
				if !sameDirectory(item.Cwd, baseCwd) {
					out = append(out, item.Cwd)
				}
				return out
			}
			if len(item.Command) > 0 {
				if p := extractWorktreeShellPath(baseCwd, item.Command[len(item.Command)-1]); p != "" {
					return []string{p}
				}
			}
		}
	}
	if recType == "response_item" && payloadType == "function_call" && fnArgs != "" {
		switch fnName {
		case "exec_command", "shell", "shell_command":
			var args struct {
				Workdir string `json:"workdir"`
				Cwd     string `json:"cwd"`
				Cmd     string `json:"cmd"`
				Command string `json:"command"`
			}
			if json.Unmarshal([]byte(fnArgs), &args) == nil {
				dir := args.Workdir
				if dir == "" {
					dir = args.Cwd
				}
				cmd := args.Cmd
				if cmd == "" {
					cmd = args.Command
				}
				var out []string
				if p := extractWorktreeShellPath(firstNonEmpty(dir, baseCwd), cmd); p != "" {
					out = append(out, p)
				}
				if dir != "" && !sameDirectory(dir, baseCwd) {
					out = append(out, dir)
				}
				return out
			}
		case "apply_patch":
			return extractApplyPatchPaths(fnArgs)
		}
	}
	return nil
}

func extractApplyPatchPaths(raw string) []string {
	// apply_patch args may be raw patch text or JSON {"input": "..."}.
	text := raw
	var obj struct {
		Input string `json:"input"`
		Patch string `json:"patch"`
	}
	if json.Unmarshal([]byte(raw), &obj) == nil {
		if obj.Input != "" {
			text = obj.Input
		} else if obj.Patch != "" {
			text = obj.Patch
		}
	}
	var out []string
	for _, line := range strings.Split(text, "\n") {
		for _, prefix := range []string{"*** Update File: ", "*** Add File: ", "*** Delete File: "} {
			if p, ok := strings.CutPrefix(strings.TrimSpace(line), prefix); ok && p != "" {
				out = append(out, strings.TrimSpace(p))
			}
		}
	}
	return out
}

func firstNonEmpty(a, b string) string {
	if a != "" {
		return a
	}
	return b
}

// antigravityTranscriptWorktreeCwd detects when an Antigravity session started
// in baseCwd is editing files or running worktree commands in a sibling git
// worktree of the same repository without calling chdir on the agy process.
func antigravityTranscriptWorktreeCwd(path, baseCwd string) string {
	info, err := os.Stat(path)
	if err != nil {
		return ""
	}
	minOffset := max(info.Size()-cwdMaxScanBytes, 0)
	return antigravityTranscriptWorktreeCwdRange(path, baseCwd, minOffset, info.Size(), cwdScanResult{}).cwd
}

func antigravityTranscriptWorktreeCwdRange(path, baseCwd string, minOffset, endOffset int64, _ cwdScanResult) cwdScanResult {
	baseCheckout, baseCommon := gitCheckoutInfo(baseCwd)
	if baseCommon == "" {
		return cwdScanResult{}
	}
	var res cwdScanResult
	scanFileRangeReverse(path, minOffset, endOffset, func(line []byte) bool {
		if !bytes.Contains(line, []byte(`"PLANNER_RESPONSE"`)) {
			return false
		}
		var step struct {
			Type      string `json:"type"`
			ToolCalls []struct {
				Name string          `json:"name"`
				Args json.RawMessage `json:"args"`
			} `json:"tool_calls"`
		}
		if json.Unmarshal(line, &step) != nil || step.Type != "PLANNER_RESPONSE" {
			return false
		}
		for i := len(step.ToolCalls) - 1; i >= 0; i-- {
			call := step.ToolCalls[i]
			target := antigravityToolWorktreeTarget(baseCwd, call.Name, call.Args)
			if target == "" {
				continue
			}
			kind, checkout := classifyWorktreeTarget(baseCheckout, baseCommon, baseCwd, target)
			switch kind {
			case worktreeSibling:
				res = cwdScanResult{cwd: checkout, decided: true}
				return true
			case worktreeSameCheckout:
				res = cwdScanResult{cwd: "", decided: true}
				return true
			}
		}
		return false
	})
	return res
}

func antigravityToolWorktreeTarget(baseCwd, name string, raw json.RawMessage) string {
	if len(raw) == 0 {
		return ""
	}
	switch name {
	case "edit_file", "write_file", "write_to_file", "replace_file_content", "multi_replace_file_content":
		var args struct {
			Path             string          `json:"Path"`
			TargetFile       string          `json:"TargetFile"`
			AbsolutePath     string          `json:"AbsolutePath"`
			ArtifactMetadata json.RawMessage `json:"ArtifactMetadata"`
		}
		if json.Unmarshal(raw, &args) == nil && len(args.ArtifactMetadata) == 0 {
			for _, candidate := range []string{args.Path, args.TargetFile, args.AbsolutePath} {
				if candidate != "" {
					return candidate
				}
			}
		}
	case "run_command":
		var args struct {
			CommandLine string `json:"CommandLine"`
			Cwd         string `json:"Cwd"`
		}
		if json.Unmarshal(raw, &args) == nil {
			if p := extractWorktreeShellPath(firstNonEmpty(args.Cwd, baseCwd), args.CommandLine); p != "" {
				return p
			}
			if args.Cwd != "" && !sameDirectory(args.Cwd, baseCwd) {
				return args.Cwd
			}
		}
	}
	return ""
}

// kiroTranscriptWorktreeCwd detects when a Kiro session started in baseCwd is
// editing files or running worktree commands in a sibling git worktree.
func kiroTranscriptWorktreeCwd(path, baseCwd string) string {
	info, err := os.Stat(path)
	if err != nil {
		return ""
	}
	minOffset := max(info.Size()-cwdMaxScanBytes, 0)
	return kiroTranscriptWorktreeCwdRange(path, baseCwd, minOffset, info.Size(), cwdScanResult{}).cwd
}

func kiroTranscriptWorktreeCwdRange(path, baseCwd string, minOffset, endOffset int64, _ cwdScanResult) cwdScanResult {
	baseCheckout, baseCommon := gitCheckoutInfo(baseCwd)
	if baseCommon == "" {
		return cwdScanResult{}
	}
	var res cwdScanResult
	scanFileRangeReverse(path, minOffset, endOffset, func(line []byte) bool {
		if !bytes.Contains(line, []byte(`"AssistantMessage"`)) {
			return false
		}
		var rec struct {
			Kind string `json:"kind"`
			Data struct {
				Content []struct {
					ToolUse *struct {
						Name  string          `json:"name"`
						Input json.RawMessage `json:"input"`
					} `json:"toolUse"`
				} `json:"content"`
			} `json:"data"`
		}
		if json.Unmarshal(line, &rec) != nil || rec.Kind != "AssistantMessage" {
			return false
		}
		for i := len(rec.Data.Content) - 1; i >= 0; i-- {
			tu := rec.Data.Content[i].ToolUse
			if tu == nil {
				continue
			}
			target := kiroToolWorktreeTarget(baseCwd, tu.Name, tu.Input)
			if target == "" {
				continue
			}
			kind, checkout := classifyWorktreeTarget(baseCheckout, baseCommon, baseCwd, target)
			switch kind {
			case worktreeSibling:
				res = cwdScanResult{cwd: checkout, decided: true}
				return true
			case worktreeSameCheckout:
				res = cwdScanResult{cwd: "", decided: true}
				return true
			}
		}
		return false
	})
	return res
}

func kiroToolWorktreeTarget(baseCwd, name string, raw json.RawMessage) string {
	if len(raw) == 0 {
		return ""
	}
	switch strings.ToLower(name) {
	case "fs_write", "write", "edit", "write_file", "edit_file":
		var in struct {
			Path     string `json:"path"`
			FilePath string `json:"file_path"`
		}
		if json.Unmarshal(raw, &in) == nil {
			return firstNonEmpty(in.Path, in.FilePath)
		}
	case "execute_bash", "shell", "bash":
		var in struct {
			Command string `json:"command"`
		}
		if json.Unmarshal(raw, &in) == nil {
			return extractWorktreeShellPath(baseCwd, in.Command)
		}
	}
	return ""
}

// messagesWorktreeCwd detects sibling-worktree edits or worktree shell
// commands from in-memory parsed messages (used by ACP sessions such as Cursor
// ACP that hold their transcript in memory).
func messagesWorktreeCwd(messages []protocol.Message, baseCwd string) string {
	baseCheckout, baseCommon := gitCheckoutInfo(baseCwd)
	if baseCommon == "" {
		return ""
	}
	for i := len(messages) - 1; i >= 0; i-- {
		m := messages[i]
		if m.Tool == nil || m.IsSidechain || m.Tool.Status == protocol.ToolError || m.Tool.Summary == "" {
			continue
		}
		var target string
		switch strings.ToLower(m.Tool.Name) {
		case "edit", "write", "edit_file", "write_file", "multiedit", "strreplace", "apply_patch":
			target = m.Tool.Summary
		case "shell", "bash", "terminal":
			target = extractWorktreeShellPath(baseCwd, m.Tool.Summary)
		default:
			continue
		}
		if target == "" {
			continue
		}
		kind, checkout := classifyWorktreeTarget(baseCheckout, baseCommon, baseCwd, target)
		switch kind {
		case worktreeSibling:
			return checkout
		case worktreeSameCheckout:
			return ""
		}
	}
	return ""
}
