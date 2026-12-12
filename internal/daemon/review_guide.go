package daemon

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"path"
	"sort"
	"strings"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

const (
	reviewGuideTimeout   = 60 * time.Second
	maxReviewGuideFiles  = 80
	maxReviewFileDiffLen = 24 << 10
)

// ReviewGuideWriter is a manager that can synthesize a Linear-style Guided
// Review from a bounded snapshot of changed files, diffs, and session intent.
// Separate from ManagerHook so daemons without a manager still serve
// deterministic guides.
type ReviewGuideWriter interface {
	WriteReviewGuide(ctx context.Context, in protocol.ReviewGuideInput) (*protocol.ReviewGuide, error)
}

func (d *Daemon) reviewGuide(ctx context.Context, req protocol.Request) protocol.Event {
	d.mu.Lock()
	session, known := d.sessions[req.SessionID]
	d.mu.Unlock()
	if !known || session.Cwd == "" {
		return workspaceError(req, "that session is no longer available")
	}
	root, err := os.OpenRoot(session.Cwd)
	if err != nil {
		return workspaceError(req, "the session directory is unavailable")
	}
	defer root.Close()

	scope := req.Scope
	if scope == "" {
		scope = "uncommitted"
	}

	var changes []protocol.WorkspaceChange
	var baseBranch string
	if scope == "branch" {
		changes, _, _, baseBranch, err = listBranchChanges(ctx, session.Cwd, root, ".")
	} else {
		changes, _, _, err = listChanges(ctx, session.Cwd, root, ".")
	}
	if err != nil {
		return workspaceError(req, err.Error())
	}
	if len(changes) == 0 {
		return protocol.Event{
			Type:      protocol.EvtReviewGuide,
			SessionID: req.SessionID,
			ReviewGuide: &protocol.ReviewGuide{
				Headline:    "Nothing changed",
				Scope:       scope,
				BaseBranch:  baseBranch,
				DiffHash:    "empty",
				GeneratedAt: time.Now().UnixMilli(),
				Source:      "fallback",
				Chapters:    []protocol.ReviewChapter{},
			},
		}
	}

	files := make([]protocol.ReviewGuideFile, 0, len(changes))
	diffBudget := maxReviewGuideFiles
	formattingHidden := 0
	for _, ch := range changes {
		cat := ch.Category
		if cat == "" {
			cat = classifyChangePath(ch.Path)
		}
		var diff string
		// Read diffs for code files (up to limit), plus tests/generated
		// when the overall diff is relatively small.
		if diffBudget > 0 && (cat == protocol.ChangeCategoryCode || len(changes) <= 16) {
			diffBudget--
			var rawDiff string
			var diffErr error
			if scope == "branch" {
				rawDiff, _, _, diffErr = branchFileDiff(ctx, session.Cwd, root, ch.Path, false)
			} else {
				rawDiff, _, diffErr = fileDiff(ctx, session.Cwd, root, ch.Path, false)
			}
			if diffErr == nil {
				formattingHidden += estimateFormattingOnlyLines(rawDiff)
				if len(rawDiff) > maxReviewFileDiffLen {
					rawDiff = rawDiff[:maxReviewFileDiffLen] + "\n…\n"
				}
				diff = rawDiff
			}
		}
		files = append(files, protocol.ReviewGuideFile{
			Path:     ch.Path,
			Status:   ch.Status,
			Category: cat,
			Added:    ch.Added,
			Removed:  ch.Removed,
			Diff:     diff,
		})
	}

	intent, agentSummary := d.reviewGuideSessionContext(ctx, req.SessionID, session)
	diffHash := hashReviewFiles(scope, intent, files)

	var note string
	if writer, ok := d.managerHook().(ReviewGuideWriter); ok {
		guideCtx, cancel := context.WithTimeout(ctx, reviewGuideTimeout)
		guide, writeErr := writer.WriteReviewGuide(guideCtx, protocol.ReviewGuideInput{
			DiffHash:         diffHash,
			Scope:            scope,
			BaseBranch:       baseBranch,
			Intent:           intent,
			AgentSummary:     agentSummary,
			FormattingHidden: formattingHidden,
			Files:            files,
			Force:            req.Force,
		})
		cancel()
		if writeErr == nil && guide != nil && len(guide.Chapters) > 0 {
			return protocol.Event{
				Type:        protocol.EvtReviewGuide,
				SessionID:   req.SessionID,
				ReviewGuide: guide,
			}
		}
		if writeErr != nil {
			note = writeErr.Error()
		}
	}

	fallback := fallbackReviewGuide(diffHash, scope, baseBranch, intent, formattingHidden, files, note)
	return protocol.Event{
		Type:        protocol.EvtReviewGuide,
		SessionID:   req.SessionID,
		ReviewGuide: &fallback,
	}
}

// reviewGuideSessionContext pulls the user's opening prompt (intent) and the
// agent's latest summary from the session transcript so the Guided Review
// explains intent -> design rather than reverse-engineering raw diffs alone.
func (d *Daemon) reviewGuideSessionContext(ctx context.Context, sessionID string, session protocol.Session) (intent, agentSummary string) {
	if d.registry == nil && d.links == nil {
		return "", ""
	}
	opening, recent, _ := d.collectHandoffTranscriptWithBudget(ctx, sessionID, 2400, 500, 900)
	intent = cleanSingleLine(opening, 140)
	if intent == "" {
		for _, turn := range recent {
			if turn.role == "user" && strings.TrimSpace(turn.text) != "" {
				intent = cleanSingleLine(turn.text, 140)
				break
			}
		}
	}
	for i := len(recent) - 1; i >= 0; i-- {
		if recent[i].role == "assistant" && strings.TrimSpace(recent[i].text) != "" {
			agentSummary = strings.TrimSpace(recent[i].text)
			if len(agentSummary) > 900 {
				agentSummary = strings.TrimSpace(agentSummary[:900]) + "…"
			}
			break
		}
	}
	return intent, agentSummary
}

func cleanSingleLine(s string, maxChars int) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	// Strip leading XML/tag scaffolding if a prompt begins with system wrappers.
	fields := strings.Fields(s)
	out := strings.Join(fields, " ")
	runes := []rune(out)
	if len(runes) > maxChars {
		return strings.TrimSpace(string(runes[:maxChars-1])) + "…"
	}
	return out
}

// estimateFormattingOnlyLines counts pure whitespace/blank-line/re-indentation
// churn inside a unified diff in memory so the header can report formatting
// noise without extra git subprocesses.
func estimateFormattingOnlyLines(diff string) int {
	if diff == "" {
		return 0
	}
	lines := strings.Split(diff, "\n")
	hidden := 0
	inHunk := false
	for i := 0; i < len(lines); {
		line := lines[i]
		if strings.HasPrefix(line, "@@ ") {
			inHunk = true
			i++
			continue
		}
		if !inHunk || len(line) == 0 {
			i++
			continue
		}
		if line[0] != '-' && line[0] != '+' {
			i++
			continue
		}
		if strings.HasPrefix(line, "---") || strings.HasPrefix(line, "+++") {
			i++
			continue
		}
		var removed []string
		for i < len(lines) && len(lines[i]) > 0 && lines[i][0] == '-' && !strings.HasPrefix(lines[i], "---") {
			removed = append(removed, lines[i][1:])
			i++
		}
		var added []string
		for i < len(lines) && len(lines[i]) > 0 && lines[i][0] == '+' && !strings.HasPrefix(lines[i], "+++") {
			added = append(added, lines[i][1:])
			i++
		}
		// Count blank lines added/removed and paired lines whose collapsed
		// whitespace text is identical.
		remNorm := map[string]int{}
		for _, r := range removed {
			norm := collapseWhitespace(r)
			if norm == "" {
				hidden++
				continue
			}
			remNorm[norm]++
		}
		for _, a := range added {
			norm := collapseWhitespace(a)
			if norm == "" {
				hidden++
				continue
			}
			if remNorm[norm] > 0 {
				remNorm[norm]--
				hidden += 2
			}
		}
	}
	return hidden
}

func collapseWhitespace(s string) string {
	return strings.Join(strings.Fields(s), "")
}

func hashReviewFiles(scope, intent string, files []protocol.ReviewGuideFile) string {
	h := sha256.New()
	fmt.Fprintf(h, "review-v4\x00%s\x00%s\x00", scope, intent)
	for _, f := range files {
		fmt.Fprintf(h, "%s\x00%s\x00%s\x00%d\x00%d\x00%s\x00", f.Path, f.Status, f.Category, f.Added, f.Removed, f.Diff)
	}
	return hex.EncodeToString(h.Sum(nil))[:32]
}

// fallbackReviewGuide groups changes deterministically by top-level directory
// when no model is available.
func fallbackReviewGuide(diffHash, scope, baseBranch, intent string, formattingHidden int, files []protocol.ReviewGuideFile, note string) protocol.ReviewGuide {
	guide := protocol.ReviewGuide{
		Intent:           intent,
		Scope:            scope,
		BaseBranch:       baseBranch,
		DiffHash:         diffHash,
		GeneratedAt:      time.Now().UnixMilli(),
		Source:           "fallback",
		Note:             note,
		FormattingHidden: formattingHidden,
	}

	var codeFiles []protocol.ReviewGuideFile
	for _, f := range files {
		switch f.Category {
		case protocol.ChangeCategoryTests:
			guide.TestFiles++
			guide.TestAdded += f.Added
			guide.TestRemoved += f.Removed
		case protocol.ChangeCategoryGenerated:
			guide.GeneratedFiles++
			guide.GenAdded += f.Added
			guide.GenRemoved += f.Removed
		default:
			guide.CodeFiles++
			guide.CodeAdded += f.Added
			guide.CodeRemoved += f.Removed
			codeFiles = append(codeFiles, f)
		}
	}

	target := codeFiles
	if len(target) == 0 {
		target = files
	}

	groups := map[string][]protocol.ReviewGuideFile{}
	var order []string
	for _, f := range target {
		dir := path.Dir(f.Path)
		if dir == "." {
			dir = "Root files"
		}
		if _, ok := groups[dir]; !ok {
			order = append(order, dir)
		}
		groups[dir] = append(groups[dir], f)
	}
	sort.Strings(order)

	chapters := make([]protocol.ReviewChapter, 0, len(order)+1)
	for _, dir := range order {
		items := groups[dir]
		paths := make([]string, len(items))
		var links []protocol.ReviewLink
		var names []string
		for i, item := range items {
			paths[i] = item.Path
			base := path.Base(item.Path)
			names = append(names, base)
			if i < 2 {
				links = append(links, protocol.ReviewLink{
					Text:      base,
					Path:      item.Path,
					StartLine: firstHunkNewStart(item.Diff),
				})
			}
		}
		idx := len(chapters) + 1
		role := protocol.ReviewRoleCore
		if idx > 1 {
			role = protocol.ReviewRoleConsequence
		}
		var summary string
		switch len(names) {
		case 1:
			summary = fmt.Sprintf("Updates %s (+%d -%d).", names[0], items[0].Added, items[0].Removed)
		case 2:
			summary = fmt.Sprintf("Updates %s and %s.", names[0], names[1])
		default:
			summary = fmt.Sprintf("Updates %s, %s, and %d more files.", names[0], names[1], len(names)-2)
		}
		title := dir
		if dir != "Root files" {
			title = "Changes in " + dir
		}
		chapters = append(chapters, protocol.ReviewChapter{
			ID:      fmt.Sprintf("ch-%d", idx),
			Index:   idx,
			Role:    role,
			Title:   title,
			Summary: summary,
			Links:   links,
			Files:   paths,
		})
	}

	if guide.CodeFiles == 1 {
		guide.Headline = "Changes to " + path.Base(codeFiles[0].Path)
	} else if guide.CodeFiles > 1 {
		guide.Headline = fmt.Sprintf("Changes across %d code files", guide.CodeFiles)
	} else {
		guide.Headline = fmt.Sprintf("Changes across %d files", len(files))
	}
	guide.Chapters = chapters
	return guide
}

func firstHunkNewStart(diff string) int {
	for _, line := range strings.Split(diff, "\n") {
		if !strings.HasPrefix(line, "@@ ") {
			continue
		}
		var oldStart, oldCount, newStart int
		if _, err := fmt.Sscanf(line, "@@ -%d,%d +%d", &oldStart, &oldCount, &newStart); err == nil && newStart > 0 {
			return newStart
		}
		if _, err := fmt.Sscanf(line, "@@ -%d +%d", &oldStart, &newStart); err == nil && newStart > 0 {
			return newStart
		}
	}
	return 1
}
