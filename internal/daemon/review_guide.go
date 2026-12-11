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
	reviewGuideTimeout   = 90 * time.Second
	maxReviewGuideFiles  = 60
	maxReviewFileDiffLen = 12 << 10
)

// ReviewGuideWriter is a manager that can synthesize a Linear-style Guided
// Review from a bounded snapshot of changed files and diffs. Separate from
// ManagerHook so daemons without a manager still serve deterministic guides.
type ReviewGuideWriter interface {
	WriteReviewGuide(ctx context.Context, diffHash, scope, baseBranch string, files []protocol.ReviewGuideFile, force bool) (*protocol.ReviewGuide, error)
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
	for _, ch := range changes {
		cat := ch.Category
		if cat == "" {
			cat = classifyChangePath(ch.Path)
		}
		var diff string
		// Always read diffs for code files (up to limit), and for tests/generated
		// when there are relatively few files.
		if diffBudget > 0 && (cat == protocol.ChangeCategoryCode || len(changes) <= 12) {
			diffBudget--
			var rawDiff string
			var diffErr error
			if scope == "branch" {
				rawDiff, _, _, diffErr = branchFileDiff(ctx, session.Cwd, root, ch.Path, false)
			} else {
				rawDiff, _, diffErr = fileDiff(ctx, session.Cwd, root, ch.Path, false)
			}
			if diffErr == nil {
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

	diffHash := hashReviewFiles(scope, files)

	var note string
	if writer, ok := d.managerHook().(ReviewGuideWriter); ok {
		guideCtx, cancel := context.WithTimeout(ctx, reviewGuideTimeout)
		guide, writeErr := writer.WriteReviewGuide(guideCtx, diffHash, scope, baseBranch, files, req.Force)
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

	fallback := fallbackReviewGuide(diffHash, scope, baseBranch, files, note)
	return protocol.Event{
		Type:        protocol.EvtReviewGuide,
		SessionID:   req.SessionID,
		ReviewGuide: &fallback,
	}
}

func hashReviewFiles(scope string, files []protocol.ReviewGuideFile) string {
	h := sha256.New()
	fmt.Fprintf(h, "review-v1\x00%s\x00", scope)
	for _, f := range files {
		fmt.Fprintf(h, "%s\x00%s\x00%s\x00%d\x00%d\x00%s\x00", f.Path, f.Status, f.Category, f.Added, f.Removed, f.Diff)
	}
	return hex.EncodeToString(h.Sum(nil))[:32]
}

// fallbackReviewGuide groups changes deterministically by top-level directory
// when no model is available, so Guided Review always renders cleanly.
func fallbackReviewGuide(diffHash, scope, baseBranch string, files []protocol.ReviewGuideFile, note string) protocol.ReviewGuide {
	guide := protocol.ReviewGuide{
		Scope:       scope,
		BaseBranch:  baseBranch,
		DiffHash:    diffHash,
		GeneratedAt: time.Now().UnixMilli(),
		Source:      "fallback",
		Note:        note,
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

	chapters := make([]protocol.ReviewChapter, 0, len(order))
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
