package limits

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Codex reports what is left of the plan three ways. Its shared daemon
// answers account/rateLimits/read, reading OpenAI with Codex's own sign-in;
// when the shared daemon isn't connected, a short-lived `codex app-server`
// asks OpenAI the same way; and if neither can answer, each reply's
// token_count event in a rollout carries the numbers as they stood then.
//
// Codex's auth.json is never read.

const (
	// codexLookback is how far back rollouts are read for limits: a week's
	// window and a day over. Anything older has reset since.
	codexLookback = 8 * 24 * time.Hour
	// codexFiles is how many of the newest rollouts are read for limits.
	codexFiles = 8
	// codexTail is how much of the end of a rollout is read: the last
	// reply's numbers are near it.
	codexTail = 2 << 20
	// codexCLITimeout bounds starting a short-lived codex app-server and
	// asking OpenAI for the account's plan and limits.
	codexCLITimeout = 10 * time.Second
	// codexCLIExit is how long codex app-server gets to exit once stdin closes.
	codexCLIExit = 2 * time.Second
	// codexLineLimit bounds one JSON-RPC line from codex app-server.
	codexLineLimit = 4 << 20
)

// CodexSnapshot is what is left of the plan Codex is signed in with.
type CodexSnapshot struct {
	// Plan is "free", "go", "plus", "pro", "team", "enterprise" and so on.
	Plan string
	// Primary and Secondary are the windows by position: the five hours
	// and the week, on a paid plan.
	Primary, Secondary *CodexWindow
	// APIKey is true when Codex is signed in with an API key instead of a
	// ChatGPT subscription.
	APIKey bool
	// At is when Codex reported it.
	At time.Time
}

// CodexWindow is one window of Codex's plan.
type CodexWindow struct {
	Used float64
	// Minutes is how long the window lasts; 0 when Codex doesn't say.
	Minutes int
	// ResetsAt is when it resets; the zero time when Codex doesn't say.
	ResetsAt time.Time
}

// readCodex asks Codex's shared daemon, then a short-lived codex app-server,
// then its rollouts, when Codex has been used or installed on this Mac.
func (r *Reader) readCodex(ctx context.Context) *result {
	now := r.now()
	var livePlan string
	var liveAPIKey bool
	tryLive := func(ask func(context.Context) (CodexSnapshot, error)) (*result, bool) {
		if ask == nil {
			return nil, false
		}
		snapshot, err := ask(ctx)
		if err != nil {
			return nil, false
		}
		if snapshot.Plan != "" && livePlan == "" {
			livePlan = snapshot.Plan
		}
		if snapshot.APIKey {
			liveAPIKey = true
		}
		if snapshot.Primary != nil || snapshot.Secondary != nil {
			if snapshot.At.IsZero() {
				snapshot.At = now
			}
			return &result{AgentLimits: codexLimits(snapshot, false, now)}, true
		}
		return nil, false
	}
	if res, ok := tryLive(r.codexDaemon); ok {
		return res
	}
	if _, ok := installed("codex"); ok {
		if res, ok := tryLive(r.codexCLI); ok {
			return res
		}
	}
	home := filepath.Join(r.home, ".codex")
	if exists(home) {
		if snapshot, ok := lastCodexRecord(home, now); ok {
			if livePlan != "" {
				snapshot.Plan = livePlan
			}
			return &result{AgentLimits: codexLimits(snapshot, true, now)}
		}
	}
	if liveAPIKey || livePlan != "" {
		return &result{AgentLimits: codexLimits(CodexSnapshot{Plan: livePlan, APIKey: liveAPIKey, At: now}, false, now)}
	}
	if !exists(home) {
		return nil
	}
	return &result{AgentLimits: protocol.AgentLimits{
		Kind: protocol.KindCodex, CheckedAt: millis(now),
		Problem: "Codex hasn't said what is left of its plan in the past week. It does with each reply.",
	}}
}

// codexLimits turns a snapshot into windows. The windows are positions, not
// lengths: without a length, a paid plan's first is its five hours and a
// free plan's its month, and the second is the week. A window the rollouts
// say has reset since is back to nothing, its next reset not yet known.
func codexLimits(snapshot CodexSnapshot, lastTurn bool, now time.Time) protocol.AgentLimits {
	agent := protocol.AgentLimits{
		Kind: protocol.KindCodex, Plan: codexPlanName(snapshot.Plan),
		CheckedAt: millis(snapshot.At), LastTurn: lastTurn,
	}
	first := 300
	planLower := strings.ToLower(strings.TrimSpace(snapshot.Plan))
	if planLower == "free" || planLower == "go" {
		first = 43200
	}
	for _, position := range []struct {
		id      string
		window  *CodexWindow
		minutes int
	}{{"primary", snapshot.Primary, first}, {"secondary", snapshot.Secondary, 10080}} {
		window := position.window
		if window == nil {
			continue
		}
		minutes := window.Minutes
		if minutes <= 0 {
			minutes = position.minutes
		}
		kind, label := "session", "Session"
		switch {
		case minutes >= 43200:
			kind, label = "monthly", "Monthly"
		case minutes >= 10080:
			kind, label = "weekly", "Weekly"
		}
		out := protocol.LimitWindow{ID: position.id, Kind: kind, Label: label, Used: clamp(window.Used),
			ResetsAt: millis(window.ResetsAt), Minutes: minutes}
		if lastTurn && !window.ResetsAt.IsZero() && !window.ResetsAt.After(now) {
			out.Used, out.ResetsAt = 0, 0
		}
		agent.Windows = append(agent.Windows, out)
	}
	if len(agent.Windows) == 0 {
		if snapshot.APIKey {
			agent.Problem = "Codex is signed in with an API key, so there are no plan limits."
		} else {
			agent.Problem = "Codex's plan reported no limits."
		}
	}
	return agent
}

// codexPlanName turns Codex's plan_type ("free", "go", "plus", "pro",
// "pro_lite", "team", "business", "enterprise", "edu") into a clean badge.
func codexPlanName(plan string) string {
	s := strings.TrimSpace(plan)
	if s == "" {
		return ""
	}
	lower := strings.ToLower(strings.NewReplacer("-", "_", " ", "_").Replace(s))
	for _, prefix := range []string{"chatgpt_", "openai_"} {
		if strings.HasPrefix(lower, prefix) {
			lower = strings.TrimPrefix(lower, prefix)
			break
		}
	}
	switch lower {
	case "prolite", "pro_lite":
		return "Pro Lite"
	case "unknown":
		return ""
	}
	return planName(lower)
}

// askCodex starts a short-lived `codex app-server --listen stdio://` and asks
// it for the signed-in ChatGPT plan and live rate limits.
func (r *Reader) askCodex(ctx context.Context) (CodexSnapshot, error) {
	binary, ok := installed("codex")
	if !ok {
		return CodexSnapshot{}, errors.New("limits: codex is not installed")
	}
	return askCodexAppServer(ctx, binary, r.home, os.Environ())
}

func askCodexAppServer(ctx context.Context, binary, dir string, env []string) (CodexSnapshot, error) {
	ctx, cancel := context.WithTimeout(ctx, codexCLITimeout)
	defer cancel()
	cmd := exec.Command(binary, "app-server", "--listen", "stdio://")
	if dir != "" {
		cmd.Dir = dir
	}
	cmd.Env = env
	inGroup(cmd)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return CodexSnapshot{}, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return CodexSnapshot{}, err
	}
	if err := cmd.Start(); err != nil {
		return CodexSnapshot{}, err
	}
	answered := false
	defer func() {
		cleanup := func() {
			_ = stdin.Close()
			exited := make(chan struct{})
			go func() {
				_ = cmd.Wait()
				close(exited)
			}()
			select {
			case <-exited:
			case <-time.After(codexCLIExit):
				killGroup(cmd)
				<-exited
			}
		}
		if answered {
			go cleanup()
		} else {
			cleanup()
		}
	}()

	type rpcReply struct {
		ID     int             `json:"id"`
		Result json.RawMessage `json:"result"`
		Error  *struct {
			Code    int    `json:"code"`
			Message string `json:"message"`
		} `json:"error"`
	}
	replies := make(chan rpcReply, 8)
	done := make(chan struct{})
	defer close(done)
	go func() {
		defer close(replies)
		lines := bufio.NewScanner(stdout)
		lines.Buffer(make([]byte, 0, 64<<10), codexLineLimit)
		for lines.Scan() {
			var msg rpcReply
			if json.Unmarshal(lines.Bytes(), &msg) != nil || msg.ID == 0 {
				continue
			}
			select {
			case replies <- msg:
			case <-done:
				return
			}
		}
	}()
	call := func(id int, method string, params any) (json.RawMessage, error) {
		req := map[string]any{"jsonrpc": "2.0", "id": id, "method": method}
		if params != nil {
			req["params"] = params
		}
		line, err := json.Marshal(req)
		if err != nil {
			return nil, err
		}
		if _, err := stdin.Write(append(line, '\n')); err != nil {
			return nil, err
		}
		for {
			select {
			case msg, ok := <-replies:
				if !ok {
					return nil, io.ErrUnexpectedEOF
				}
				if msg.ID != id {
					continue
				}
				if msg.Error != nil {
					return nil, errors.New(msg.Error.Message)
				}
				return msg.Result, nil
			case <-ctx.Done():
				killGroup(cmd)
				return nil, ctx.Err()
			}
		}
	}
	if _, err := call(1, "initialize", map[string]any{
		"clientInfo": map[string]string{"name": "agentman", "version": "1.0"},
	}); err != nil {
		return CodexSnapshot{}, err
	}
	if _, err := stdin.Write([]byte(`{"jsonrpc":"2.0","method":"initialized"}` + "\n")); err != nil {
		return CodexSnapshot{}, err
	}

	type rpcWindow struct {
		UsedPercent        float64 `json:"usedPercent"`
		WindowDurationMins int     `json:"windowDurationMins"`
		ResetsAt           int64   `json:"resetsAt"`
	}
	type rpcBucket struct {
		LimitID   string     `json:"limitId"`
		PlanType  string     `json:"planType"`
		Primary   *rpcWindow `json:"primary"`
		Secondary *rpcWindow `json:"secondary"`
	}
	var snapshot CodexSnapshot
	if raw, err := call(2, "account/rateLimits/read", nil); err == nil {
		var reply struct {
			RateLimits rpcBucket            `json:"rateLimits"`
			ByLimitID  map[string]rpcBucket `json:"rateLimitsByLimitId"`
		}
		if json.Unmarshal(raw, &reply) == nil {
			bucket := reply.RateLimits
			if codexBucket, ok := reply.ByLimitID["codex"]; ok {
				bucket = codexBucket
			} else if bucket.LimitID != "" && bucket.LimitID != "codex" {
				bucket = rpcBucket{}
			}
			toWindow := func(w *rpcWindow) *CodexWindow {
				if w == nil {
					return nil
				}
				out := &CodexWindow{Used: w.UsedPercent, Minutes: w.WindowDurationMins}
				if w.ResetsAt > 0 {
					out.ResetsAt = time.Unix(w.ResetsAt, 0)
				}
				return out
			}
			snapshot.Plan = bucket.PlanType
			snapshot.Primary = toWindow(bucket.Primary)
			snapshot.Secondary = toWindow(bucket.Secondary)
		}
	}
	if snapshot.Plan == "" || (snapshot.Primary == nil && snapshot.Secondary == nil) {
		if raw, err := call(3, "account/read", map[string]any{"refreshToken": false}); err == nil {
			var reply struct {
				Account *struct {
					Type     string `json:"type"`
					PlanType string `json:"planType"`
				} `json:"account"`
			}
			if json.Unmarshal(raw, &reply) == nil && reply.Account != nil {
				if snapshot.Plan == "" {
					snapshot.Plan = reply.Account.PlanType
				}
				if reply.Account.Type == "apiKey" {
					snapshot.APIKey = true
				}
			}
		}
	}
	if snapshot.Plan == "" && snapshot.Primary == nil && snapshot.Secondary == nil && !snapshot.APIKey {
		return CodexSnapshot{}, errors.New("limits: codex app-server reported no account or limits")
	}
	answered = true
	return snapshot, nil
}

// codexRecord is the part of a rollout line read for limits.
type codexRecord struct {
	Timestamp time.Time `json:"timestamp"`
	Type      string    `json:"type"`
	Payload   struct {
		Type       string `json:"type"`
		RateLimits *struct {
			// LimitID is the metered bucket: "codex", or absent from older
			// Codex, for Codex's own; another product's is passed over.
			LimitID   *string            `json:"limit_id"`
			PlanType  string             `json:"plan_type"`
			Primary   *codexRecordWindow `json:"primary"`
			Secondary *codexRecordWindow `json:"secondary"`
		} `json:"rate_limits"`
	} `json:"payload"`
}

type codexRecordWindow struct {
	UsedPercent   float64 `json:"used_percent"`
	WindowMinutes int     `json:"window_minutes"`
	// ResetsAt is in seconds since 1970; older Codex said how many seconds
	// from the reply instead.
	ResetsAt        int64 `json:"resets_at"`
	ResetsInSeconds int64 `json:"resets_in_seconds"`
}

func (w *codexRecordWindow) window(at time.Time) *CodexWindow {
	if w == nil {
		return nil
	}
	out := &CodexWindow{Used: w.UsedPercent, Minutes: w.WindowMinutes}
	switch {
	case w.ResetsAt > 0:
		out.ResetsAt = time.Unix(w.ResetsAt, 0)
	case w.ResetsInSeconds > 0:
		out.ResetsAt = at.Add(time.Duration(w.ResetsInSeconds) * time.Second)
	}
	return out
}

// lastCodexRecord finds the newest limits in the rollouts written in the past
// week: of the few written to last, the newest reply that carried them.
func lastCodexRecord(codexHome string, now time.Time) (CodexSnapshot, bool) {
	type rollout struct {
		path    string
		written time.Time
	}
	var rollouts []rollout
	since := now.Add(-codexLookback)
	for _, dir := range []string{"sessions", "archived_sessions"} {
		filepath.WalkDir(filepath.Join(codexHome, dir), func(path string, entry fs.DirEntry, err error) error {
			if err != nil || entry.IsDir() || !strings.HasSuffix(entry.Name(), ".jsonl") ||
				!strings.HasPrefix(entry.Name(), "rollout-") {
				return nil
			}
			if info, err := entry.Info(); err == nil && info.ModTime().After(since) {
				rollouts = append(rollouts, rollout{path, info.ModTime()})
			}
			return nil
		})
	}
	sort.Slice(rollouts, func(i, j int) bool { return rollouts[i].written.After(rollouts[j].written) })
	var best CodexSnapshot
	found := false
	for i, file := range rollouts {
		// A rollout written to before the newest numbers found can't hold
		// newer ones.
		if i >= codexFiles || found && file.written.Before(best.At) {
			break
		}
		if snapshot, ok := lastRecordIn(file.path); ok && (!found || snapshot.At.After(best.At)) {
			best, found = snapshot, true
		}
	}
	return best, found
}

// lastRecordIn reads the end of one rollout for the last reply that carried
// Codex's own limits.
func lastRecordIn(path string) (CodexSnapshot, bool) {
	file, err := os.Open(path)
	if err != nil {
		return CodexSnapshot{}, false
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return CodexSnapshot{}, false
	}
	start := max(0, info.Size()-codexTail)
	data, err := io.ReadAll(io.NewSectionReader(file, start, info.Size()-start))
	if err != nil {
		return CodexSnapshot{}, false
	}
	for len(data) > 0 {
		cut := bytes.LastIndexByte(data, '\n')
		line := data[cut+1:]
		data = data[:max(cut, 0)]
		if !bytes.Contains(line, []byte(`"rate_limits"`)) {
			continue
		}
		var record codexRecord
		if json.Unmarshal(line, &record) != nil || record.Type != "event_msg" || record.Payload.Type != "token_count" {
			continue
		}
		limits := record.Payload.RateLimits
		if limits == nil || limits.LimitID != nil && *limits.LimitID != "" && *limits.LimitID != "codex" ||
			limits.Primary == nil && limits.Secondary == nil {
			continue
		}
		return CodexSnapshot{
			Plan:      limits.PlanType,
			Primary:   limits.Primary.window(record.Timestamp),
			Secondary: limits.Secondary.window(record.Timestamp),
			At:        record.Timestamp,
		}, true
	}
	return CodexSnapshot{}, false
}
