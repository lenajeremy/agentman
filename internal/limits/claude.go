package limits

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Claude Code answers its SDK's get_usage request with the numbers its /usage
// screen shows: how much of the plan's five hours and week is used, and of
// any per-model week, which it reads from Anthropic with its own sign-in.
// Asking takes starting Claude Code with no prompt, as T3 Code does: nothing
// is sent to a model, no conversation is written, no hook or MCP server runs.
// The protocol is marked experimental, so everything that knows its shape is
// in this file. Checked against Claude Code 2.1.316 on 2026-11-01.

const (
	// claudeTimeout bounds starting Claude Code and asking it, which reads
	// the account over the network.
	claudeTimeout = 30 * time.Second
	// claudeAuthTimeout bounds `claude auth status --json`, which reads
	// Claude Code's local sign-in state without hitting Anthropic's usage API.
	claudeAuthTimeout = 5 * time.Second
	// claudeExit is how long Claude Code is given to leave once answered.
	claudeExit = 3 * time.Second
	// claudeLineLimit bounds one line Claude Code writes. Its answer to
	// initialize lists every command, agent and model it knows.
	claudeLineLimit = 32 << 20
	// claudeDebugLimit bounds how much of a temporary debug log is scanned
	// when get_usage returns null rate_limits.
	claudeDebugLimit = 512 << 10
	// claudeDefault429Cooldown is used when Claude Code logs a 429 without a
	// Retry-After duration; claudeMax429Cooldown bounds the stored backoff.
	claudeDefault429Cooldown = 5 * time.Minute
	claudeMax429Cooldown     = 2 * time.Hour
)

// claudeArgs start Claude Code speaking its SDK's protocol on stdin and
// stdout, with nothing kept and nothing run besides it: no conversation
// written, the hooks Agentman and others put in the user's settings off, and
// no MCP server started. The user's own settings are still read, as they may
// say how Claude Code signs in.
var claudeArgs = []string{
	"--input-format", "stream-json",
	"--output-format", "stream-json",
	"--verbose",
	"--no-session-persistence",
	"--setting-sources", "user",
	"--settings", `{"disableAllHooks":true}`,
	"--strict-mcp-config",
}

// claudeEnv is the daemon's environment for Claude Code, without what would
// make it think it runs inside another Claude Code, and with it told to leave
// updates, IDEs and claude.ai's MCP servers alone.
func claudeEnv(env []string) []string {
	out := make([]string, 0, len(env)+4)
	for _, entry := range env {
		name, _, _ := strings.Cut(entry, "=")
		if name == "CLAUDECODE" || name == "CLAUDE_CODE_ENTRYPOINT" {
			continue
		}
		out = append(out, entry)
	}
	return append(out,
		"DISABLE_AUTOUPDATER=1",
		"ENABLE_CLAUDEAI_MCP_SERVERS=false",
		"CLAUDE_CODE_AUTO_CONNECT_IDE=0",
		"CLAUDE_CODE_IDE_SKIP_AUTO_INSTALL=1",
	)
}

// claudeAuthStatus is the non-secret part of `claude auth status --json`.
// It reports the exact plan tier (e.g. "max_5x", "max_20x", "pro", "free")
// without hitting Anthropic's rate-limited /api/oauth/usage endpoint.
type claudeAuthStatus struct {
	LoggedIn         bool   `json:"loggedIn"`
	AuthMethod       string `json:"authMethod"`
	APIProvider      string `json:"apiProvider"`
	LoginExpiresAt   string `json:"loginExpiresAt"`
	OrgID            string `json:"orgId"`
	SubscriptionType string `json:"subscriptionType"`
	PlanTier         string `json:"planTier"`
	StoredOrgUUID    string `json:"storedLoginOrganizationUuid"`
}

// key fingerprints the current Claude sign-in and plan without storing any
// credential, so re-logging in or changing plans immediately clears any
// stored 429 cooldown.
func (a claudeAuthStatus) key() string {
	parts := []string{a.AuthMethod, a.OrgID, a.StoredOrgUUID, a.SubscriptionType, a.PlanTier, a.LoginExpiresAt}
	joined := strings.Join(parts, "|")
	if strings.Trim(joined, "|") == "" {
		return ""
	}
	return joined
}

// claudeUsage is the part of get_usage's answer read here, plus non-wire
// metadata from initialize, `claude auth status`, and error diagnosis.
type claudeUsage struct {
	// SubscriptionType is "pro", "max", "team" or "enterprise"; null for an
	// API key.
	SubscriptionType *string `json:"subscription_type"`
	// RateLimitsAvailable is false when the plan has no such limits: an API
	// key, Bedrock or Vertex.
	RateLimitsAvailable bool              `json:"rate_limits_available"`
	RateLimits          *claudeRateLimits `json:"rate_limits"`

	// Metadata gathered alongside get_usage (not part of get_usage JSON).
	PlanTier             string        `json:"-"`
	InitSubscriptionType string        `json:"-"`
	AuthMethod           string        `json:"-"`
	LoggedIn             bool          `json:"-"`
	HTTPStatus           int           `json:"-"`
	RetryAfter           time.Duration `json:"-"`
}

type claudeRateLimits struct {
	FiveHour       *claudeWindow `json:"five_hour"`
	SevenDay       *claudeWindow `json:"seven_day"`
	SevenDayOpus   *claudeWindow `json:"seven_day_opus"`
	SevenDaySonnet *claudeWindow `json:"seven_day_sonnet"`
	// ModelScoped is each model's own week, named by the server.
	ModelScoped []struct {
		DisplayName string `json:"display_name"`
		claudeWindow
	} `json:"model_scoped"`
	// ExtraUsage is paid usage past the plan, with a monthly cap.
	ExtraUsage *struct {
		IsEnabled    bool     `json:"is_enabled"`
		MonthlyLimit *float64 `json:"monthly_limit"`
		UsedCredits  *float64 `json:"used_credits"`
		Utilization  *float64 `json:"utilization"`
	} `json:"extra_usage"`
}

// claudeWindow is one window: Utilization is 0 to 100, ResetsAt ISO 8601.
type claudeWindow struct {
	Utilization *float64 `json:"utilization"`
	ResetsAt    *string  `json:"resets_at"`
}

// readClaude asks Claude Code, when it is installed.
func (r *Reader) readClaude(ctx context.Context) *result {
	if _, ok := installed("claude"); !ok {
		return nil
	}
	now := r.now()
	var (
		auth  claudeAuthStatus
		usage claudeUsage
		err   error
	)
	if r.hasClaudeCooldown(now) {
		// While throttled, check local auth status first so we skip spawning
		// Claude for get_usage unless the user switched accounts or plans.
		if r.claudeAuth != nil {
			if status, authErr := r.claudeAuth(ctx); authErr == nil {
				auth = status
			}
		}
		if wait, active := r.claudeCooldown(now, auth.key()); active {
			cooldownUsage := claudeUsage{
				RateLimitsAvailable: true,
				PlanTier:            auth.PlanTier,
				AuthMethod:          auth.AuthMethod,
				LoggedIn:            auth.LoggedIn,
				HTTPStatus:          429,
				RetryAfter:          wait,
			}
			if auth.SubscriptionType != "" {
				sub := auth.SubscriptionType
				cooldownUsage.SubscriptionType = &sub
			}
			return &result{failed: true, AgentLimits: claudeLimits(cooldownUsage, now)}
		}
		usage, err = r.claude(ctx)
	} else {
		// No active cooldown: read local auth tier and live usage in parallel.
		var wg sync.WaitGroup
		wg.Add(1)
		go func() {
			defer wg.Done()
			usage, err = r.claude(ctx)
		}()
		if r.claudeAuth != nil {
			wg.Add(1)
			go func() {
				defer wg.Done()
				if status, authErr := r.claudeAuth(ctx); authErr == nil {
					auth = status
				}
			}()
		}
		wg.Wait()
	}
	authKey := auth.key()
	if err != nil {
		return &result{failed: true, AgentLimits: protocol.AgentLimits{
			Kind:      protocol.KindClaude,
			Plan:      claudePlanName(auth.PlanTier, auth.SubscriptionType, "", auth.LoggedIn, auth.AuthMethod),
			CheckedAt: millis(now),
			Problem:   "Claude Code didn't say what is left of its plan just now.",
		}}
	}
	if usage.PlanTier == "" {
		usage.PlanTier = auth.PlanTier
	}
	if usage.AuthMethod == "" {
		usage.AuthMethod = auth.AuthMethod
	}
	if !usage.LoggedIn {
		usage.LoggedIn = auth.LoggedIn
	}
	if usage.SubscriptionType == nil && auth.SubscriptionType != "" {
		sub := auth.SubscriptionType
		usage.SubscriptionType = &sub
	}
	if usage.RateLimitsAvailable && usage.RateLimits == nil {
		if usage.HTTPStatus == 429 {
			retry := usage.RetryAfter
			if retry <= 0 {
				retry = claudeDefault429Cooldown
			}
			if retry > claudeMax429Cooldown {
				retry = claudeMax429Cooldown
			}
			usage.RetryAfter = retry
			r.setClaudeCooldown(now.Add(retry), authKey)
		}
		return &result{failed: true, AgentLimits: claudeLimits(usage, now)}
	}
	r.clearClaudeCooldown(authKey)
	return &result{AgentLimits: claudeLimits(usage, now)}
}

// claudeLimits turns get_usage's answer into windows, the five hours first.
// Opus's and Sonnet's own weeks come from older Claude Codes, each model's
// week from newer ones; a week named both ways is shown once.
func claudeLimits(usage claudeUsage, now time.Time) protocol.AgentLimits {
	agent := protocol.AgentLimits{Kind: protocol.KindClaude, CheckedAt: millis(now)}
	subType := ""
	if usage.SubscriptionType != nil {
		subType = *usage.SubscriptionType
	}
	agent.Plan = claudePlanName(usage.PlanTier, subType, usage.InitSubscriptionType, usage.LoggedIn, usage.AuthMethod)
	switch {
	case !usage.RateLimitsAvailable:
		if agent.Plan == "Free" {
			agent.Problem = "Claude's Free plan doesn't report usage limits here."
		} else {
			agent.Problem = "Claude Code isn't signed in to a Claude plan, so there are no plan limits."
		}
		return agent
	case usage.RateLimits == nil:
		switch {
		case usage.HTTPStatus == 429:
			if wait := formatRetryWait(usage.RetryAfter); wait != "" {
				agent.Problem = "Anthropic temporarily rate-limited usage checks. Try again in " + wait + "."
			} else {
				agent.Problem = "Anthropic temporarily rate-limited usage checks. Try again in a moment."
			}
		case usage.HTTPStatus == 401 || usage.HTTPStatus == 403:
			agent.Problem = "Claude Code couldn't authenticate for plan limits. Run `claude auth login`, then refresh."
		default:
			agent.Problem = "Claude Code couldn't read its plan's limits just now."
		}
		return agent
	}
	limits := usage.RateLimits
	add := func(id, kind, label string, minutes int, window *claudeWindow) {
		if window == nil || window.Utilization == nil {
			return
		}
		for _, have := range agent.Windows {
			if have.ID == id {
				return
			}
		}
		out := protocol.LimitWindow{ID: id, Kind: kind, Label: label, Used: clamp(*window.Utilization), Minutes: minutes}
		if window.ResetsAt != nil {
			if at, err := time.Parse(time.RFC3339, *window.ResetsAt); err == nil {
				out.ResetsAt = at.UnixMilli()
			}
		}
		agent.Windows = append(agent.Windows, out)
	}
	add("five_hour", "session", "Session", 300, limits.FiveHour)
	add("seven_day", "weekly", "Weekly", 10080, limits.SevenDay)
	for _, model := range limits.ModelScoped {
		if name := strings.TrimSpace(model.DisplayName); name != "" {
			add(weekOf(name), "weekly", "Weekly · "+name, 10080, &model.claudeWindow)
		}
	}
	add(weekOf("Opus"), "weekly", "Weekly · Opus", 10080, limits.SevenDayOpus)
	add(weekOf("Sonnet"), "weekly", "Weekly · Sonnet", 10080, limits.SevenDaySonnet)
	if extra := limits.ExtraUsage; extra != nil && extra.IsEnabled {
		used := extra.Utilization
		if extra.UsedCredits != nil && extra.MonthlyLimit != nil && *extra.MonthlyLimit > 0 {
			share := *extra.UsedCredits / *extra.MonthlyLimit * 100
			used = &share
		}
		add("extra_usage", "monthly", "Extra usage", 0, &claudeWindow{Utilization: used})
	}
	if len(agent.Windows) == 0 {
		agent.Problem = "Claude Code's plan reported no limits."
	}
	return agent
}

var (
	notWordy             = regexp.MustCompile(`[^a-z0-9]+`)
	multiplierWord       = regexp.MustCompile(`^\d+x$`)
	claude429RetryRegexp = regexp.MustCompile(`429 remembered for this bearer; not asking again for (\d+)s`)
	claudeStatusRegexp   = regexp.MustCompile(`Failed to load usage data: Request failed with status code (\d+)`)
)

// weekOf is the id of a model's own week: "seven_day_opus".
func weekOf(model string) string {
	return "seven_day_" + strings.Trim(notWordy.ReplaceAllString(strings.ToLower(model), "_"), "_")
}

// planName writes a plan as its maker does: "max" is "Max", "max_5x" is
// "Max 5x", "pro_lite" is "Pro Lite".
func planName(plan string) string {
	plan = strings.TrimSpace(strings.NewReplacer("_", " ", "-", " ").Replace(plan))
	if plan == "" {
		return ""
	}
	words := strings.Fields(plan)
	for i, w := range words {
		lower := strings.ToLower(w)
		switch {
		case multiplierWord.MatchString(lower):
			words[i] = lower
		case lower == "ai" || lower == "api":
			words[i] = strings.ToUpper(lower)
		default:
			words[i] = strings.ToUpper(lower[:1]) + lower[1:]
		}
	}
	return strings.Join(words, " ")
}

// claudePlanName turns Claude Code's plan tier and subscription type into a
// specific plan label: "max_5x" -> "Max 5x", "max_20x" -> "Max 20x",
// "pro" -> "Pro", "free" -> "Free".
func claudePlanName(planTier, subscriptionType, initSubType string, loggedIn bool, authMethod string) string {
	if tier := normalizeClaudeTier(planTier); tier != "" {
		return tier
	}
	if sub := normalizeClaudeTier(subscriptionType); sub != "" {
		return sub
	}
	if init := normalizeClaudeTier(initSubType); init != "" {
		return init
	}
	if loggedIn && strings.EqualFold(strings.TrimSpace(authMethod), "claude.ai") {
		return "Free"
	}
	return ""
}

func normalizeClaudeTier(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	lower := strings.ToLower(strings.NewReplacer("-", "_", " ", "_").Replace(s))
	switch lower {
	case "default_claude_ai", "claude_ai", "claude_free", "free":
		return "Free"
	case "default_claude_pro", "claude_pro", "pro":
		return "Pro"
	case "default_claude_max", "claude_max", "max":
		return "Max"
	case "default_claude_max_5x", "claude_max_5x", "max_5x":
		return "Max 5x"
	case "default_claude_max_20x", "claude_max_20x", "max_20x":
		return "Max 20x"
	case "default_claude_team", "claude_team", "team":
		return "Team"
	case "default_claude_enterprise", "claude_enterprise", "enterprise":
		return "Enterprise"
	}
	for _, prefix := range []string{"default_claude_", "claude_", "default_"} {
		if strings.HasPrefix(lower, prefix) {
			lower = strings.TrimPrefix(lower, prefix)
			break
		}
	}
	return planName(lower)
}

// formatRetryWait formats a cooldown as "1h 12m" or "32m", or "" under a minute.
func formatRetryWait(d time.Duration) string {
	if d < time.Minute {
		return ""
	}
	minutes := int((d + 30*time.Second) / time.Minute)
	hours := minutes / 60
	rest := minutes % 60
	if hours > 0 {
		if rest == 0 {
			return fmt.Sprintf("%dh", hours)
		}
		return fmt.Sprintf("%dh %dm", hours, rest)
	}
	return fmt.Sprintf("%dm", minutes)
}

// parseClaudeUsageFailure scans Claude Code's temporary debug log when
// get_usage returned null rate_limits, extracting the HTTP status and any
// remembered 429 retry window.
func parseClaudeUsageFailure(data []byte) (status int, retryAfter time.Duration) {
	if matches := claude429RetryRegexp.FindAllSubmatch(data, -1); len(matches) > 0 {
		if secs, err := strconv.Atoi(string(matches[len(matches)-1][1])); err == nil && secs > 0 {
			return 429, time.Duration(secs) * time.Second
		}
		return 429, 0
	}
	if matches := claudeStatusRegexp.FindAllSubmatch(data, -1); len(matches) > 0 {
		if code, err := strconv.Atoi(string(matches[len(matches)-1][1])); err == nil && code > 0 {
			return code, 0
		}
	}
	return 0, 0
}

// askClaudeAuth asks `claude auth status --json` for the exact plan tier.
func (r *Reader) askClaudeAuth(ctx context.Context) (claudeAuthStatus, error) {
	binary, ok := installed("claude")
	if !ok {
		return claudeAuthStatus{}, errors.New("limits: Claude Code is not installed")
	}
	return askClaudeAuth(ctx, binary, r.home, claudeEnv(os.Environ()))
}

func askClaudeAuth(ctx context.Context, binary, dir string, env []string) (claudeAuthStatus, error) {
	ctx, cancel := context.WithTimeout(ctx, claudeAuthTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, binary, "auth", "status", "--json")
	cmd.Dir = dir
	cmd.Env = env
	inGroup(cmd)
	cmd.Cancel = func() error {
		killGroup(cmd)
		return nil
	}
	cmd.WaitDelay = time.Second
	out := &cappedBuffer{limit: 64 << 10}
	cmd.Stdout = out
	err := cmd.Run()
	if ctx.Err() != nil {
		return claudeAuthStatus{}, ctx.Err()
	}
	if err != nil && out.Len() == 0 {
		return claudeAuthStatus{}, err
	}
	return parseClaudeAuthStatus(out.Bytes())
}

// parseClaudeAuthStatus decodes the first JSON object in `claude auth status`
// output, ignoring any trailing terminal control bytes that Claude Code may
// emit after the JSON body.
func parseClaudeAuthStatus(data []byte) (claudeAuthStatus, error) {
	start := bytes.IndexByte(data, '{')
	if start < 0 {
		return claudeAuthStatus{}, errors.New("limits: no JSON object in claude auth status")
	}
	var status claudeAuthStatus
	if err := json.NewDecoder(bytes.NewReader(data[start:])).Decode(&status); err != nil {
		return claudeAuthStatus{}, err
	}
	return status, nil
}

// claudeMessage is one line from Claude Code: of them, only the answers to
// what was asked are read.
type claudeMessage struct {
	Type     string `json:"type"`
	Response struct {
		Subtype   string          `json:"subtype"`
		RequestID string          `json:"request_id"`
		Error     string          `json:"error"`
		Response  json.RawMessage `json:"response"`
	} `json:"response"`
}

// askClaude starts Claude Code, introduces itself as its SDK does, and asks
// for the plan's usage, leaving out the scan of local transcripts that the
// /usage screen also shows.
func (r *Reader) askClaude(ctx context.Context) (claudeUsage, error) {
	binary, ok := installed("claude")
	if !ok {
		return claudeUsage{}, errors.New("limits: Claude Code is not installed")
	}
	return askClaude(ctx, binary, r.home, claudeEnv(os.Environ()))
}

func askClaude(ctx context.Context, binary, dir string, env []string) (claudeUsage, error) {
	ctx, cancel := context.WithTimeout(ctx, claudeTimeout)
	defer cancel()
	args := append([]string(nil), claudeArgs...)
	var debugPath string
	if f, err := os.CreateTemp("", "agentman-claude-limits-*.log"); err == nil {
		debugPath = f.Name()
		_ = f.Close()
		args = append(args, "--debug-file", debugPath)
	}
	cmd := exec.Command(binary, args...)
	cmd.Dir = dir
	cmd.Env = env
	inGroup(cmd)
	stdin, err := cmd.StdinPipe()
	if err != nil {
		if debugPath != "" {
			_ = os.Remove(debugPath)
		}
		return claudeUsage{}, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		if debugPath != "" {
			_ = os.Remove(debugPath)
		}
		return claudeUsage{}, err
	}
	if err := cmd.Start(); err != nil {
		if debugPath != "" {
			_ = os.Remove(debugPath)
		}
		return claudeUsage{}, err
	}
	// Claude Code leaves when its input ends; one that doesn't, or that was
	// given up on, is stopped with all it started. On success, shut down in
	// the background so the caller doesn't wait on Node/Bun teardown after
	// the usage JSON has already arrived.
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
			case <-time.After(claudeExit):
				killGroup(cmd)
				<-exited
			}
			if debugPath != "" {
				_ = os.Remove(debugPath)
			}
		}
		if answered {
			go cleanup()
		} else {
			cleanup()
		}
	}()

	// The answers are read on their own, so that a Claude Code that stops
	// talking can be given up on.
	answers := make(chan claudeMessage, 4)
	asked := make(chan struct{})
	defer close(asked)
	go func() {
		defer close(answers)
		lines := bufio.NewScanner(stdout)
		lines.Buffer(make([]byte, 0, 64<<10), claudeLineLimit)
		for lines.Scan() {
			var message claudeMessage
			if json.Unmarshal(lines.Bytes(), &message) != nil || message.Type != "control_response" {
				continue
			}
			select {
			case answers <- message:
			case <-asked:
				return
			}
		}
	}()
	ask := func(id string, request map[string]any) (json.RawMessage, error) {
		line, err := json.Marshal(map[string]any{"type": "control_request", "request_id": id, "request": request})
		if err != nil {
			return nil, err
		}
		if _, err := stdin.Write(append(line, '\n')); err != nil {
			return nil, err
		}
		for {
			select {
			case message, ok := <-answers:
				if !ok {
					return nil, io.ErrUnexpectedEOF
				}
				if message.Response.RequestID != id {
					continue
				}
				if message.Response.Subtype != "success" {
					return nil, fmt.Errorf("limits: Claude Code refused %s", request["subtype"])
				}
				return message.Response.Response, nil
			case <-ctx.Done():
				killGroup(cmd)
				return nil, ctx.Err()
			}
		}
	}
	initRaw, err := ask("agentman-init", map[string]any{"subtype": "initialize"})
	if err != nil {
		return claudeUsage{}, err
	}
	var initInfo struct {
		Account struct {
			SubscriptionType string `json:"subscriptionType"`
		} `json:"account"`
	}
	_ = json.Unmarshal(initRaw, &initInfo)
	answer, err := ask("agentman-usage", map[string]any{"subtype": "get_usage", "skip_behaviors": true})
	if err != nil {
		return claudeUsage{}, err
	}
	var usage claudeUsage
	if err := json.Unmarshal(answer, &usage); err != nil {
		return claudeUsage{}, err
	}
	usage.InitSubscriptionType = initInfo.Account.SubscriptionType
	if usage.RateLimitsAvailable && usage.RateLimits == nil && debugPath != "" {
		if f, err := os.Open(debugPath); err == nil {
			data, _ := io.ReadAll(io.LimitReader(f, claudeDebugLimit))
			_ = f.Close()
			usage.HTTPStatus, usage.RetryAfter = parseClaudeUsageFailure(data)
		}
	}
	answered = true
	return usage, nil
}
