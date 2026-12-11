package daemon

import (
	"context"
	"encoding/json"
	"fmt"
	"os/exec"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

const (
	prCacheTTL    = 45 * time.Second
	prListTimeout = 8 * time.Second
	maxPRResults  = 25
	maxPRFetch    = 50
)

type cachedPRs struct {
	at  time.Time
	prs []protocol.PullRequest
}

type prCache struct {
	mu      sync.Mutex
	entries map[string]cachedPRs
}

// prFetcher runs `gh pr list` for a directory. Swappable in tests.
var prFetcher = fetchGitHubPRs

func (c *prCache) list(ctx context.Context, key, cwd string) []protocol.PullRequest {
	c.mu.Lock()
	if c.entries == nil {
		c.entries = map[string]cachedPRs{}
	}
	if entry, ok := c.entries[key]; ok && time.Since(entry.at) < prCacheTTL {
		prs := entry.prs
		c.mu.Unlock()
		return prs
	}
	c.mu.Unlock()

	prs := prFetcher(ctx, cwd)
	c.mu.Lock()
	c.entries[key] = cachedPRs{at: time.Now(), prs: prs}
	c.mu.Unlock()
	return prs
}

type ghPRRow struct {
	Number      int    `json:"number"`
	Title       string `json:"title"`
	State       string `json:"state"`
	HeadRefName string `json:"headRefName"`
	URL         string `json:"url"`
	IsDraft     bool   `json:"isDraft"`
	UpdatedAt   string `json:"updatedAt"`
	Author      struct {
		Login string `json:"login"`
	} `json:"author"`
}

func fetchGitHubPRs(ctx context.Context, cwd string) []protocol.PullRequest {
	gh, err := exec.LookPath("gh")
	if err != nil {
		return nil
	}
	runCtx, cancel := context.WithTimeout(ctx, prListTimeout)
	defer cancel()
	out, err := runGitAction(runCtx, cwd, gh, "pr", "list",
		"--limit", strconv.Itoa(maxPRFetch),
		"--state", "all",
		"--json", "number,title,state,headRefName,author,url,isDraft,updatedAt")
	if err != nil || strings.TrimSpace(out) == "" {
		return nil
	}
	return parseGitHubPRs(out)
}

func parseGitHubPRs(raw string) []protocol.PullRequest {
	var rows []ghPRRow
	if err := json.Unmarshal([]byte(raw), &rows); err != nil {
		return nil
	}
	out := make([]protocol.PullRequest, 0, len(rows))
	for _, r := range rows {
		if r.Number <= 0 {
			continue
		}
		out = append(out, protocol.PullRequest{
			Number:    r.Number,
			Title:     strings.TrimSpace(r.Title),
			State:     strings.ToUpper(strings.TrimSpace(r.State)),
			Branch:    strings.TrimSpace(r.HeadRefName),
			Author:    strings.TrimSpace(r.Author.Login),
			URL:       strings.TrimSpace(r.URL),
			Draft:     r.IsDraft,
			UpdatedAt: r.UpdatedAt,
		})
	}
	return out
}

func (d *Daemon) listPRs(ctx context.Context, req protocol.Request) protocol.Event {
	var cwd string
	if req.SessionID == "" {
		dir, err := launchDirectory(req.Path, false)
		if err != nil {
			return workspaceError(req, strings.TrimPrefix(err.Error(), "daemon: "))
		}
		cwd = dir
	} else {
		session, known := d.resolveParentSession(ctx, req.SessionID)
		if !known || session.Cwd == "" {
			return workspaceError(req, "that session is no longer available")
		}
		cwd = session.Cwd
	}

	cacheKey := cwd
	if d.projects != nil {
		if root := d.projects.lookup(cwd); root != "" {
			cacheKey = root
		}
	}

	all := d.prs.list(ctx, cacheKey, cwd)
	query := strings.TrimPrefix(strings.TrimSpace(req.Text), "#")
	found := rankPRs(query, all, maxPRResults)
	if found == nil {
		found = []protocol.PullRequest{}
	}
	return protocol.Event{Type: protocol.EvtPRs, SessionID: req.SessionID, PRs: found}
}

func rankPRs(query string, prs []protocol.PullRequest, limit int) []protocol.PullRequest {
	if len(prs) == 0 {
		return nil
	}
	if query == "" {
		if len(prs) > limit {
			return append([]protocol.PullRequest(nil), prs[:limit]...)
		}
		return append([]protocol.PullRequest(nil), prs...)
	}

	type scored struct {
		pr    protocol.PullRequest
		score int
		index int
	}
	lower := strings.ToLower(query)
	var matches []scored
	for i, pr := range prs {
		numStr := strconv.Itoa(pr.Number)
		best := -1
		if numStr == lower {
			best = 10000
		} else if strings.HasPrefix(numStr, lower) {
			best = 5000 - len(numStr)
		} else {
			haystack := strings.ToLower(fmt.Sprintf("#%d %s %s %s", pr.Number, pr.Title, pr.Branch, pr.Author))
			if s, ok := fuzzyScore(lower, haystack); ok {
				best = s
			}
		}
		if best >= 0 {
			matches = append(matches, scored{pr: pr, score: best, index: i})
		}
	}
	sort.Slice(matches, func(i, j int) bool {
		if matches[i].score != matches[j].score {
			return matches[i].score > matches[j].score
		}
		return matches[i].index < matches[j].index
	})
	if len(matches) > limit {
		matches = matches[:limit]
	}
	out := make([]protocol.PullRequest, len(matches))
	for i, m := range matches {
		out[i] = m.pr
	}
	return out
}
