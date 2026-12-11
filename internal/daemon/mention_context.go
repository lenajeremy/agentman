package daemon

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

const (
	referencedContextOpen   = "<referenced_context>"
	referencedContextHeader = "Attached context from Agentman mentions:"
	referencedContextClose  = "</referenced_context>"

	maxMentionRefs           = 8
	maxExpandedMentionRefs   = 6
	mentionTotalBudgetBytes  = 10 * 1024
	mentionPerRefBudgetBytes = 4200
	mentionMinRefBudgetBytes = 900
	mentionPRDetailTTL       = 60 * time.Second
	mentionPRDetailTimeout   = 6 * time.Second
	mentionMaxProjectFiles   = 15
	mentionMaxProjectEntries = 25
	mentionMaxPRFiles        = 25
	mentionMaxPRBodyBytes    = 1400
)

type ghPRFile struct {
	Path      string `json:"path"`
	Additions int    `json:"additions"`
	Deletions int    `json:"deletions"`
}

type prDetail struct {
	Number       int
	Title        string
	State        string
	Draft        bool
	HeadBranch   string
	BaseBranch   string
	Author       string
	URL          string
	Body         string
	Additions    int
	Deletions    int
	ChangedFiles int
	Files        []ghPRFile
}

type cachedPRDetail struct {
	at     time.Time
	detail *prDetail
}

type prDetailCache struct {
	mu      sync.Mutex
	entries map[string]cachedPRDetail
}

// prDetailFetcher runs `gh pr view <num>` for a repository directory.
// Swappable in unit tests.
var prDetailFetcher = fetchGitHubPRDetail

// mentionHomeDir returns the user's home directory for validating project
// mentions. Swappable in unit tests.
var mentionHomeDir = os.UserHomeDir

func (c *prDetailCache) get(ctx context.Context, cacheKey, cwd string, number int) *prDetail {
	key := fmt.Sprintf("%s#%d", cacheKey, number)
	c.mu.Lock()
	if c.entries == nil {
		c.entries = map[string]cachedPRDetail{}
	}
	if entry, ok := c.entries[key]; ok && time.Since(entry.at) < mentionPRDetailTTL {
		detail := entry.detail
		c.mu.Unlock()
		return detail
	}
	c.mu.Unlock()

	detail := prDetailFetcher(ctx, cwd, number)
	c.mu.Lock()
	c.entries[key] = cachedPRDetail{at: time.Now(), detail: detail}
	c.mu.Unlock()
	return detail
}

type ghPRDetailRow struct {
	Number       int        `json:"number"`
	Title        string     `json:"title"`
	State        string     `json:"state"`
	IsDraft      bool       `json:"isDraft"`
	HeadRefName  string     `json:"headRefName"`
	BaseRefName  string     `json:"baseRefName"`
	URL          string     `json:"url"`
	Body         string     `json:"body"`
	Additions    int        `json:"additions"`
	Deletions    int        `json:"deletions"`
	ChangedFiles int        `json:"changedFiles"`
	Files        []ghPRFile `json:"files"`
	Author       struct {
		Login string `json:"login"`
	} `json:"author"`
}

func fetchGitHubPRDetail(ctx context.Context, cwd string, number int) *prDetail {
	if cwd == "" || number <= 0 {
		return nil
	}
	gh, err := exec.LookPath("gh")
	if err != nil {
		return nil
	}
	runCtx, cancel := context.WithTimeout(ctx, mentionPRDetailTimeout)
	defer cancel()
	out, err := runGitAction(runCtx, cwd, gh, "pr", "view", strconv.Itoa(number),
		"--json", "number,title,state,isDraft,headRefName,baseRefName,author,url,body,additions,deletions,changedFiles,files")
	if err != nil || strings.TrimSpace(out) == "" {
		return nil
	}
	return parseGitHubPRDetail(out)
}

func parseGitHubPRDetail(raw string) *prDetail {
	var row ghPRDetailRow
	if err := json.Unmarshal([]byte(raw), &row); err != nil || row.Number <= 0 {
		return nil
	}
	return &prDetail{
		Number:       row.Number,
		Title:        strings.TrimSpace(row.Title),
		State:        strings.ToUpper(strings.TrimSpace(row.State)),
		Draft:        row.IsDraft,
		HeadBranch:   strings.TrimSpace(row.HeadRefName),
		BaseBranch:   strings.TrimSpace(row.BaseRefName),
		Author:       strings.TrimSpace(row.Author.Login),
		URL:          strings.TrimSpace(row.URL),
		Body:         strings.TrimSpace(row.Body),
		Additions:    row.Additions,
		Deletions:    row.Deletions,
		ChangedFiles: row.ChangedFiles,
		Files:        row.Files,
	}
}

func validateMentionRefs(refs []protocol.MentionRef) error {
	if len(refs) == 0 {
		return nil
	}
	if len(refs) > maxMentionRefs {
		return fmt.Errorf("daemon: too many referenced mentions")
	}
	for _, ref := range refs {
		if len(ref.ID) > maxSessionIDBytes || len(ref.Name) > 512 ||
			len(ref.Path) > maxWirePathBytes || len(ref.Branch) > 256 || len(ref.URL) > 1024 {
			return fmt.Errorf("daemon: mention reference is too large")
		}
		for _, field := range []string{ref.ID, ref.Name, ref.Path, ref.Branch, ref.URL} {
			if strings.ContainsRune(field, '\x00') || containsTerminalControl(field) {
				return fmt.Errorf("daemon: mention reference contains invalid characters")
			}
		}
		switch ref.Kind {
		case protocol.MentionThread:
			if strings.TrimSpace(ref.ID) == "" {
				return fmt.Errorf("daemon: thread reference is missing an id")
			}
		case protocol.MentionProject:
			if strings.TrimSpace(ref.Path) == "" {
				return fmt.Errorf("daemon: project reference is missing a path")
			}
		case protocol.MentionPR:
			if ref.Number <= 0 || ref.Number > 10_000_000 {
				return fmt.Errorf("daemon: invalid pull request number")
			}
		default:
			return fmt.Errorf("daemon: unsupported mention reference kind")
		}
	}
	return nil
}

// stripReferencedContext removes a trailing Agentman mention-context block so
// nested thread mentions and handoffs do not recursively re-embed older blocks.
func stripReferencedContext(text string) string {
	marker := referencedContextOpen + "\n" + referencedContextHeader
	start := strings.LastIndex(text, marker)
	if start < 0 {
		return text
	}
	rest := text[start:]
	end := strings.LastIndex(rest, referencedContextClose)
	if end < 0 {
		return text
	}
	if strings.TrimSpace(rest[end+len(referencedContextClose):]) != "" {
		return text
	}
	return strings.TrimSpace(text[:start])
}

func escapeMentionAttr(raw string) string {
	s := sanitizeHandoffText(raw)
	s = strings.ReplaceAll(s, "\n", " ")
	s = strings.ReplaceAll(s, "\t", " ")
	s = strings.ReplaceAll(s, `"`, `'`)
	s = strings.ReplaceAll(s, "<", "(")
	s = strings.ReplaceAll(s, ">", ")")
	return strings.TrimSpace(s)
}

func dedupeMentionRefs(refs []protocol.MentionRef) []protocol.MentionRef {
	seen := make(map[string]struct{}, len(refs))
	out := make([]protocol.MentionRef, 0, min(len(refs), maxExpandedMentionRefs))
	for _, ref := range refs {
		var key string
		switch ref.Kind {
		case protocol.MentionThread:
			key = "thread:" + strings.TrimSpace(ref.ID)
		case protocol.MentionProject:
			key = "project:" + filepath.Clean(strings.TrimSpace(ref.Path))
		case protocol.MentionPR:
			key = fmt.Sprintf("pr:%d", ref.Number)
		default:
			continue
		}
		if _, dup := seen[key]; dup {
			continue
		}
		seen[key] = struct{}{}
		out = append(out, ref)
		if len(out) >= maxExpandedMentionRefs {
			break
		}
	}
	return out
}

// appendMentionContext expands @thread, @project, and #PR references into a
// budgeted <referenced_context> block appended to text before delivery.
func (d *Daemon) appendMentionContext(ctx context.Context, cwd, text string, refs []protocol.MentionRef) string {
	deduped := dedupeMentionRefs(refs)
	if len(deduped) == 0 {
		return text
	}

	// Never truncate the user's own message; only give the expansion block
	// whatever budget fits comfortably within maxMessageBytes.
	room := maxMessageBytes - 512 - len(text)
	if room < 400 {
		return text
	}
	totalBudget := min(mentionTotalBudgetBytes, room)
	remaining := totalBudget

	var blocks []string
	for i, ref := range deduped {
		left := len(deduped) - i
		perRef := remaining / left
		if perRef > mentionPerRefBudgetBytes {
			perRef = mentionPerRefBudgetBytes
		}
		if perRef < mentionMinRefBudgetBytes && remaining >= mentionMinRefBudgetBytes {
			perRef = mentionMinRefBudgetBytes
		}
		if perRef < 256 {
			break
		}

		var block string
		switch ref.Kind {
		case protocol.MentionThread:
			block = d.expandThreadMention(ctx, ref, perRef)
		case protocol.MentionProject:
			block = d.expandProjectMention(ctx, ref, perRef)
		case protocol.MentionPR:
			block = d.expandPRMention(ctx, cwd, ref, perRef)
		}
		block = sanitizeHandoffText(block)
		if block == "" {
			continue
		}
		blocks = append(blocks, block)
		remaining -= len(block) + 2
		if remaining < 256 {
			break
		}
	}

	if len(blocks) == 0 {
		return text
	}

	var b strings.Builder
	b.Grow(len(text) + totalBudget)
	if trimmed := strings.TrimRight(text, "\n "); trimmed != "" {
		b.WriteString(trimmed)
		b.WriteString("\n\n")
	}
	b.WriteString(referencedContextOpen)
	b.WriteString("\n")
	b.WriteString(referencedContextHeader)
	b.WriteString("\n")
	b.WriteString(strings.Join(blocks, "\n\n"))
	b.WriteString("\n")
	b.WriteString(referencedContextClose)
	return b.String()
}

func (d *Daemon) expandThreadMention(ctx context.Context, ref protocol.MentionRef, budget int) string {
	sess, found := d.resolveParentSession(ctx, ref.ID)
	name := ref.Name
	cwd := ref.Path
	kind := ""
	if found {
		if sess.Name != "" {
			name = sess.Name
		}
		if sess.Cwd != "" {
			cwd = sess.Cwd
		}
		kind = string(sess.Kind)
	}
	if name == "" {
		name = ref.ID
	}

	var attrs []string
	attrs = append(attrs, fmt.Sprintf(`id="%s"`, escapeMentionAttr(ref.ID)))
	attrs = append(attrs, fmt.Sprintf(`name="%s"`, escapeMentionAttr(name)))
	if kind != "" {
		attrs = append(attrs, fmt.Sprintf(`agent="%s"`, escapeMentionAttr(kind)))
	}
	if cwd != "" {
		attrs = append(attrs, fmt.Sprintf(`folder="%s"`, escapeMentionAttr(cwd)))
	}

	var body strings.Builder
	if !found {
		body.WriteString("Transcript unavailable (session could not be found on disk).")
	} else {
		gitInfo := gitContextSummary(ctx, sess.Cwd)
		if gitInfo != "" {
			gitInfo = truncateUTF8(gitInfo, min(600, budget/4), "…")
			body.WriteString(gitInfo)
			body.WriteString("\n\n")
		}

		transcriptBudget := budget - body.Len() - 180
		if transcriptBudget < 512 {
			transcriptBudget = 512
		}
		openingMax := min(700, transcriptBudget/4)
		turnMax := min(900, transcriptBudget/2)
		opening, recent, omitted := d.collectHandoffTranscriptWithBudget(ctx, sess.ID, transcriptBudget, openingMax, turnMax)
		if opening == "" && len(recent) == 0 {
			body.WriteString("No messages recorded in this thread yet.")
		} else {
			if opening != "" {
				body.WriteString("Original request:\n")
				body.WriteString(opening)
				body.WriteString("\n\n")
			}
			if omitted > 0 {
				fmt.Fprintf(&body, "[%d earlier messages omitted]\n\n", omitted)
			}
			for _, turn := range recent {
				switch turn.role {
				case "user":
					body.WriteString("User: ")
				case "assistant":
					body.WriteString("Assistant: ")
				default:
					body.WriteString("Tool: ")
				}
				body.WriteString(turn.text)
				body.WriteString("\n")
			}
		}
	}

	content := strings.TrimSpace(body.String())
	if maxContent := budget - 140; maxContent > 200 && len(content) > maxContent {
		content = truncateUTF8(content, maxContent, "…")
	}
	return fmt.Sprintf("<thread %s>\n%s\n</thread>", strings.Join(attrs, " "), content)
}

func (d *Daemon) isKnownMentionDir(resolved string) bool {
	d.mu.Lock()
	for _, s := range d.sessions {
		if s.Cwd == resolved {
			d.mu.Unlock()
			return true
		}
	}
	d.mu.Unlock()

	d.folders.mu.Lock()
	for _, s := range d.folders.sessions {
		if s.Cwd == resolved {
			d.folders.mu.Unlock()
			return true
		}
	}
	d.folders.mu.Unlock()
	return false
}

func (d *Daemon) resolveMentionProjectDir(raw string) (string, bool) {
	cleaned := filepath.Clean(strings.TrimSpace(raw))
	if cleaned == "" || !filepath.IsAbs(cleaned) {
		return "", false
	}
	resolved, err := filepath.EvalSymlinks(cleaned)
	if err != nil {
		return "", false
	}
	info, err := os.Stat(resolved)
	if err != nil || !info.IsDir() {
		return "", false
	}

	known := d.isKnownMentionDir(resolved) || d.isKnownMentionDir(cleaned)
	// Reject credential / private directories regardless of location.
	for _, part := range strings.Split(filepath.ToSlash(resolved), "/") {
		if part == "" {
			continue
		}
		if privatePart(part) {
			return "", false
		}
	}

	if known {
		return resolved, true
	}

	home, err := mentionHomeDir()
	if err != nil || home == "" {
		return "", false
	}
	if evalHome, err := filepath.EvalSymlinks(home); err == nil {
		home = evalHome
	}
	rel, err := filepath.Rel(home, resolved)
	if err != nil || rel == "." || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", false
	}
	// Disallow hidden directories directly inside home (e.g. ~/.ssh, ~/.gnupg, ~/.aws).
	for _, part := range strings.Split(filepath.ToSlash(rel), "/") {
		if strings.HasPrefix(part, ".") || privatePart(part) {
			return "", false
		}
	}
	return resolved, true
}

var skipProjectEntries = map[string]bool{
	"node_modules": true,
	"dist":         true,
	"build":        true,
	"target":       true,
	"DerivedData":  true,
	"__pycache__":  true,
	"vendor":       true,
	".git":         true,
}

func hasPrivatePathSegment(rel string) bool {
	cleaned := strings.Trim(strings.TrimSpace(rel), `"`)
	// Handle rename format "old -> new" from git status --porcelain.
	for _, side := range strings.Split(cleaned, " -> ") {
		for _, part := range strings.Split(filepath.ToSlash(strings.TrimSpace(side)), "/") {
			if part != "" && privatePart(part) {
				return true
			}
		}
	}
	return false
}

func porcelainFilePath(line string) string {
	// git status --porcelain=v1 format: "XY path" (3 bytes prefix).
	if len(line) > 3 {
		return strings.TrimSpace(line[3:])
	}
	return strings.TrimSpace(line)
}

func (d *Daemon) expandProjectMention(ctx context.Context, ref protocol.MentionRef, budget int) string {
	name := strings.TrimSpace(ref.Name)
	resolved, ok := d.resolveMentionProjectDir(ref.Path)
	if name == "" {
		if ok {
			name = filepath.Base(resolved)
		} else {
			name = filepath.Base(ref.Path)
		}
	}
	if !ok {
		return fmt.Sprintf(`<project name="%s" path="%s">
Directory could not be read from disk.
</project>`, escapeMentionAttr(name), escapeMentionAttr(ref.Path))
	}

	var lines []string
	if state, err := gitState(ctx, resolved); err == nil && state != nil {
		var branchLine string
		if state.Branch != "" {
			branchLine = "Git branch: " + sanitizeHandoffText(state.Branch)
			if state.Ahead > 0 || state.Behind > 0 {
				branchLine += fmt.Sprintf(" (ahead %d, behind %d)", state.Ahead, state.Behind)
			}
		}
		if branchLine != "" {
			lines = append(lines, branchLine)
		}
		if out, _, err := runGit(ctx, resolved, "status", "--porcelain=v1", "--untracked-files=normal"); err == nil {
			var dirty []string
			totalDirty := 0
			for _, rawLine := range strings.Split(strings.TrimRight(out, "\n"), "\n") {
				if strings.TrimSpace(rawLine) == "" {
					continue
				}
				if hasPrivatePathSegment(porcelainFilePath(rawLine)) {
					continue
				}
				totalDirty++
				if len(dirty) < mentionMaxProjectFiles {
					dirty = append(dirty, sanitizeHandoffText(rawLine))
				}
			}
			if len(dirty) > 0 {
				header := fmt.Sprintf("Uncommitted changes (%d):", totalDirty)
				if totalDirty > len(dirty) {
					dirty = append(dirty, fmt.Sprintf("… +%d more", totalDirty-len(dirty)))
				}
				lines = append(lines, header+"\n  "+strings.Join(dirty, "\n  "))
			} else {
				lines = append(lines, "Working tree: clean")
			}
		}
	}

	if entries, err := os.ReadDir(resolved); err == nil {
		var names []string
		extra := 0
		for _, entry := range entries {
			n := entry.Name()
			if strings.HasPrefix(n, ".") || privatePart(n) || skipProjectEntries[n] {
				continue
			}
			if entry.IsDir() {
				n += "/"
			}
			names = append(names, sanitizeHandoffText(n))
		}
		sort.Strings(names)
		if len(names) > mentionMaxProjectEntries {
			extra = len(names) - mentionMaxProjectEntries
			names = names[:mentionMaxProjectEntries]
		}
		if len(names) > 0 {
			summary := "Top-level files: " + strings.Join(names, ", ")
			if extra > 0 {
				summary += fmt.Sprintf(" (+%d more)", extra)
			}
			lines = append(lines, summary)
		}
	}

	content := strings.Join(lines, "\n")
	if content == "" {
		content = "Empty project directory."
	}
	if maxContent := budget - 140; maxContent > 200 && len(content) > maxContent {
		content = truncateUTF8(content, maxContent, "…")
	}
	return fmt.Sprintf(`<project name="%s" path="%s">
%s
</project>`, escapeMentionAttr(name), escapeMentionAttr(resolved), content)
}

func (d *Daemon) expandPRMention(ctx context.Context, cwd string, ref protocol.MentionRef, budget int) string {
	repoDir := cwd
	if ref.Path != "" {
		if safe, ok := d.resolveMentionProjectDir(ref.Path); ok {
			repoDir = safe
		}
	}

	cacheKey := repoDir
	if d.projects != nil && repoDir != "" {
		if root := d.projects.lookup(repoDir); root != "" {
			cacheKey = root
		}
	}

	detail := d.prDetails.get(ctx, cacheKey, repoDir, ref.Number)

	title := ref.Name
	state := ""
	headBranch := ref.Branch
	baseBranch := ""
	author := ""
	url := ref.URL
	bodyText := ""
	var files []ghPRFile
	additions, deletions, changedFiles := 0, 0, 0

	if detail != nil {
		if detail.Title != "" {
			title = detail.Title
		}
		state = detail.State
		if detail.Draft {
			state = "DRAFT"
		}
		if detail.HeadBranch != "" {
			headBranch = detail.HeadBranch
		}
		baseBranch = detail.BaseBranch
		author = detail.Author
		if detail.URL != "" {
			url = detail.URL
		}
		bodyText = sanitizeHandoffText(detail.Body)
		files = detail.Files
		additions = detail.Additions
		deletions = detail.Deletions
		changedFiles = detail.ChangedFiles
	}

	var attrs []string
	attrs = append(attrs, fmt.Sprintf(`number="%d"`, ref.Number))
	if title != "" {
		attrs = append(attrs, fmt.Sprintf(`title="%s"`, escapeMentionAttr(title)))
	}
	if state != "" {
		attrs = append(attrs, fmt.Sprintf(`state="%s"`, escapeMentionAttr(state)))
	}

	var lines []string
	var meta []string
	if headBranch != "" {
		if baseBranch != "" {
			meta = append(meta, fmt.Sprintf("Branch: %s -> %s", sanitizeHandoffText(headBranch), sanitizeHandoffText(baseBranch)))
		} else {
			meta = append(meta, "Branch: "+sanitizeHandoffText(headBranch))
		}
	}
	if author != "" {
		meta = append(meta, "Author: @"+sanitizeHandoffText(author))
	}
	if changedFiles > 0 || additions > 0 || deletions > 0 {
		count := changedFiles
		if count == 0 {
			count = len(files)
		}
		meta = append(meta, fmt.Sprintf("Diff: +%d -%d across %d files", additions, deletions, count))
	}
	if len(meta) > 0 {
		lines = append(lines, strings.Join(meta, " | "))
	}
	if url != "" {
		lines = append(lines, "URL: "+sanitizeHandoffText(url))
	}
	if bodyText != "" {
		bodyCap := min(mentionMaxPRBodyBytes, max(300, budget/2))
		lines = append(lines, "Description:\n"+truncateUTF8(bodyText, bodyCap, "…"))
	}
	if len(files) > 0 {
		var fileLines []string
		for i, f := range files {
			if i >= mentionMaxPRFiles {
				break
			}
			p := sanitizeHandoffText(f.Path)
			if p == "" {
				continue
			}
			fileLines = append(fileLines, fmt.Sprintf("  %s (+%d/-%d)", p, f.Additions, f.Deletions))
		}
		total := changedFiles
		if total < len(files) {
			total = len(files)
		}
		if total > len(fileLines) {
			fileLines = append(fileLines, fmt.Sprintf("  … +%d more files", total-len(fileLines)))
		}
		if len(fileLines) > 0 {
			lines = append(lines, "Changed files:\n"+strings.Join(fileLines, "\n"))
		}
	}
	if len(lines) == 0 {
		lines = append(lines, fmt.Sprintf("Pull request #%d (additional details unavailable offline).", ref.Number))
	}

	content := strings.Join(lines, "\n")
	if maxContent := budget - 140; maxContent > 200 && len(content) > maxContent {
		content = truncateUTF8(content, maxContent, "…")
	}
	return fmt.Sprintf("<pull_request %s>\n%s\n</pull_request>", strings.Join(attrs, " "), content)
}
