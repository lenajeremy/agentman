package manager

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
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/anthropics/anthropic-sdk-go"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Subscription-backed Model adapter: runs Agentman through one of the user's
// already-signed-in CLI agent subscriptions (Claude Code, Codex, Antigravity,
// or Gemini CLI) so Agentman needs no separate API key.

const (
	subAuto      = ""
	subClaude    = "claude"
	subCodex     = "codex"
	subAgy       = "agy"
	subOpenCode  = "opencode"
	subKiro      = "kiro"
	subCursorCLI = "cursor-cli"
	subGemini    = "gemini"
	subAPIKey    = "api_key"
)

type subscriptionDef struct {
	id     string
	name   string
	binary string
}

var subscriptionDefs = []subscriptionDef{
	{id: subClaude, name: "Claude Code", binary: "claude"},
	{id: subCodex, name: "Codex", binary: "codex"},
	{id: subAgy, name: "Antigravity", binary: "agy"},
	{id: subOpenCode, name: "OpenCode", binary: "opencode"},
	{id: subKiro, name: "Kiro", binary: "kiro-cli"},
	{id: subCursorCLI, name: "Cursor", binary: "agent"},
	{id: subGemini, name: "Gemini CLI", binary: "gemini"},
}

func validSubscriptionSetting(value string) bool {
	switch value {
	case "", "auto", subClaude, subCodex, subAgy, subOpenCode, subKiro, subCursorCLI, subGemini, subAPIKey:
		return true
	}
	return false
}

func subscriptionName(id string) string {
	for _, def := range subscriptionDefs {
		if def.id == id {
			return def.name
		}
	}
	return id
}

// defaultDetectSubscriptions reports which supported CLIs exist on PATH.
// Under `go test`, it reports none unless overridden via Config.DetectSubscriptions
// so unit tests remain hermetic regardless of CLIs installed on the host.
func defaultDetectSubscriptions() []protocol.SubscriptionOption {
	out := make([]protocol.SubscriptionOption, len(subscriptionDefs))
	inTest := testing.Testing()
	for i, def := range subscriptionDefs {
		avail := false
		if !inTest {
			_, err := lookUpSubscriptionBinary(def.binary)
			avail = err == nil
		}
		out[i] = protocol.SubscriptionOption{
			ID:        def.id,
			Name:      def.name,
			Available: avail,
		}
	}
	return out
}

func lookUpSubscriptionBinary(binary string) (string, error) {
	if path, err := exec.LookPath(binary); err == nil {
		return path, nil
	}
	home := homeDir()
	candidates := []string{
		filepath.Join(home, ".local", "bin", binary),
		filepath.Join("/opt/homebrew/bin", binary),
		filepath.Join("/usr/local/bin", binary),
	}
	for _, candidate := range candidates {
		if info, err := os.Stat(candidate); err == nil && !info.IsDir() && info.Mode()&0o111 != 0 {
			return candidate, nil
		}
	}
	return "", exec.ErrNotFound
}

// resolveSubscription picks the active CLI subscription given the user's
// setting and detected local subscriptions.
//
//   - "api_key": never uses a subscription (uses API key only).
//   - "claude" | "codex" | "agy" | "gemini": uses that subscription when available.
//   - "" | "auto": picks the first available subscription so no API key is needed.
func resolveSubscription(setting string, options []protocol.SubscriptionOption) string {
	if setting == subAPIKey {
		return ""
	}
	if setting != "" && setting != "auto" {
		for _, opt := range options {
			if opt.ID == setting && opt.Available {
				return opt.ID
			}
		}
		return ""
	}
	for _, opt := range options {
		if opt.Available {
			return opt.ID
		}
	}
	return ""
}

// subscriptionError wraps a CLI subscription failure with an actionable user message.
type subscriptionError struct {
	Sub    string
	Detail string
}

func (e *subscriptionError) Error() string {
	return fmt.Sprintf("subscription %s: %s", e.Sub, e.Detail)
}

func (e *subscriptionError) isAuthOrQuota() bool {
	lower := strings.ToLower(e.Detail)
	for _, needle := range []string{
		"not logged in", "sign in", "authenticate", "unauthorized", "login",
		"payment", "past due", "billing", "oauth_not_allowed", "oauth_org_not_allowed",
		"permission_error", "403", "rate limit", "quota", "usage limit", "429",
		"not found", "no such file", "subscription", "exhausted",
	} {
		if strings.Contains(lower, needle) {
			return true
		}
	}
	return outOfCredits(lower)
}

// outOfCredits reports whether a refusal, in lower case, is for want of
// credits: "Your AI credits balance is too low to continue."
func outOfCredits(lower string) bool {
	return strings.Contains(lower, "credits balance") || strings.Contains(lower, "credit balance") ||
		strings.Contains(lower, "out of credits") || strings.Contains(lower, "insufficient credits")
}

func (e *subscriptionError) UserMessage() string {
	name := subscriptionName(e.Sub)
	lower := strings.ToLower(e.Detail)
	switch {
	case outOfCredits(lower):
		return fmt.Sprintf("%s is out of AI credits. Add credits, or pick another subscription in Settings.", name)
	case strings.Contains(lower, "payment"), strings.Contains(lower, "past due"),
		strings.Contains(lower, "billing"), strings.Contains(lower, "oauth_not_allowed"):
		return fmt.Sprintf("%s billing or org access failed. Switch to another subscription in Settings.", name)
	case strings.Contains(lower, "not logged in"), strings.Contains(lower, "sign in"),
		strings.Contains(lower, "authenticate"), strings.Contains(lower, "unauthorized"),
		strings.Contains(lower, "login"):
		return fmt.Sprintf("%s isn't signed in. Run `%s` to sign in, or pick another subscription in Settings.", name, e.Sub)
	case strings.Contains(lower, "rate limit"), strings.Contains(lower, "quota"),
		strings.Contains(lower, "usage limit"), strings.Contains(lower, "429"), strings.Contains(lower, "exhausted"):
		return fmt.Sprintf("%s hit its usage limit. Try again shortly or pick another subscription in Settings.", name)
	case strings.Contains(lower, "not found"), strings.Contains(lower, "no such file"):
		return fmt.Sprintf("%s isn't installed on this Mac. Pick another subscription in Settings.", name)
	}
	if detail := strings.TrimSpace(e.Detail); detail != "" {
		return fmt.Sprintf("%s couldn't reply: %s", name, clip(detail, 180))
	}
	return fmt.Sprintf("%s couldn't reply. Try again or pick another subscription in Settings.", name)
}

type cliRunner func(ctx context.Context, binary string, args []string, dir string, env []string, stdin string, onLine func(string)) (stderr string, err error)

type cliModel struct {
	sub    string
	binary string
	run    cliRunner
	// home is where the CLIs keep their data; tidying is the deleting of
	// what finished runs left there.
	home    string
	tidying sync.WaitGroup
	// keep, when set, is used in place of the service's AgyUsageKeeper.
	keep AgyUsageKeeper
}

// AgyUsageKeeper keeps what agy conversations cost, so Usage still counts
// them once they are deleted, and returns the IDs it kept: only those may be
// deleted.
type AgyUsageKeeper func(ctx context.Context, ids ...string) ([]string, error)

var agyKeeper atomic.Pointer[AgyUsageKeeper]

// SetAgyUsageKeeper is how the service keeps what Agentman's own agy runs
// cost before their conversations are deleted. Until it is set, they aren't
// deleted.
func SetAgyUsageKeeper(keep AgyUsageKeeper) { agyKeeper.Store(&keep) }

func (c *cliModel) keeper() AgyUsageKeeper {
	if c.keep != nil {
		return c.keep
	}
	if keep := agyKeeper.Load(); keep != nil {
		return *keep
	}
	return nil
}

func newCLIModel(sub string) Model {
	return &cliModel{
		sub:  sub,
		run:  runCLICommand,
		home: homeDir(),
	}
}

func (c *cliModel) resolveBinary() (string, error) {
	if c.binary != "" {
		return c.binary, nil
	}
	for _, def := range subscriptionDefs {
		if def.id == c.sub {
			return lookUpSubscriptionBinary(def.binary)
		}
	}
	return "", fmt.Errorf("unknown subscription %q", c.sub)
}

func (c *cliModel) Stream(
	ctx context.Context,
	params anthropic.BetaMessageNewParams,
	onText func(string),
) (*anthropic.BetaMessage, error) {
	wire, err := encodeClaudeWire(params)
	if err != nil {
		return nil, err
	}
	prompt, hasTools := buildCLIPrompt(wire)
	binary, err := c.resolveBinary()
	if err != nil {
		return nil, &subscriptionError{Sub: c.sub, Detail: err.Error()}
	}
	dir, err := os.MkdirTemp("", "agentman-sub-*")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)

	args, env, stdinText := c.commandSpec(wire, prompt)
	var acc cliAccumulator
	acc.sub = c.sub
	if onText != nil && !hasTools {
		acc.onText = onText
	}

	if c.sub == subAgy {
		// agy's own log of the run goes with the run's folder.
		args = append([]string{"--log-file", filepath.Join(dir, "agy.log")}, args...)
		defer func() { c.forgetAgy(binary, acc.conversation) }()
	}

	stderr, runErr := c.run(ctx, binary, args, dir, env, stdinText, acc.consumeLine)
	if runErr != nil {
		if errors.Is(ctx.Err(), context.Canceled) {
			return nil, context.Canceled
		}
		detail := acc.errText
		if detail == "" {
			detail = strings.TrimSpace(stderr)
		}
		if detail == "" {
			detail = runErr.Error()
		}
		return nil, &subscriptionError{Sub: c.sub, Detail: detail}
	}

	if acc.errText != "" {
		return nil, &subscriptionError{Sub: c.sub, Detail: acc.errText}
	}
	fullText := acc.text()

	var cleanText string
	var toolCalls []parsedToolCall
	if hasTools {
		cleanText, toolCalls = extractToolCalls(fullText)
		if onText != nil && cleanText != "" {
			onText(cleanText)
		}
	} else {
		cleanText = fullText
	}

	return buildBetaMessage(string(params.Model), cleanText, toolCalls)
}

// agyForgetTimeout bounds deleting one conversation, which takes agy about a
// second.
const agyForgetTimeout = 30 * time.Second

var agyConversationID = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)

// forgetAgy deletes the conversation a finished run left in agy's history,
// with agy's own command, in the background, once what it cost is kept for
// Usage. agy has no way to run without saving one, half a megabyte each, and
// Agentman makes thousands: a title for every few steps an agent takes. Only
// an ID the run itself gave is deleted.
func (c *cliModel) forgetAgy(binary, id string) {
	if !agyConversationID.MatchString(id) {
		return
	}
	keep := c.keeper()
	if keep == nil {
		return
	}
	c.tidying.Go(func() {
		ctx, cancel := context.WithTimeout(context.Background(), agyForgetTimeout)
		defer cancel()
		if kept, err := keep(ctx, id); err != nil || !slices.Equal(kept, []string{id}) {
			return
		}
		_ = c.deleteAgy(ctx, binary, []string{id})
	})
}

// deleteAgy deletes conversations with agy's own command, and the folders of
// notes the command leaves.
func (c *cliModel) deleteAgy(ctx context.Context, binary string, ids []string) error {
	// With no IDs, agy's command would delete every conversation.
	if len(ids) == 0 {
		return nil
	}
	for _, id := range ids {
		if !agyConversationID.MatchString(id) {
			return fmt.Errorf("manager: %q is no agy conversation", id)
		}
	}
	_, err := c.run(ctx, binary, append([]string{"conversations", "clean", "--yes"}, ids...), os.TempDir(), cleanSubscriptionEnv(os.Environ()), "", nil)
	if err != nil {
		return err
	}
	if c.home != "" {
		for _, id := range ids {
			_ = os.RemoveAll(filepath.Join(c.home, ".gemini", "antigravity-cli", "brain", id))
		}
	}
	return nil
}

// ForgetAgyConversations deletes agy conversations with agy's own command,
// and the folders of notes it leaves. The caller keeps what they cost first.
func ForgetAgyConversations(ctx context.Context, ids []string) error {
	binary, err := lookUpSubscriptionBinary("agy")
	if err != nil {
		return err
	}
	c := &cliModel{sub: subAgy, binary: binary, run: runCLICommand, home: homeDir()}
	return c.deleteAgy(ctx, binary, ids)
}

func (c *cliModel) commandSpec(wire claudeWire, prompt string) ([]string, []string, string) {
	baseEnv := append(cleanSubscriptionEnv(os.Environ()), "AGENTMAN_INTERNAL=1")
	switch c.sub {
	case subClaude:
		args := []string{
			"-p",
			"--output-format", "stream-json",
			"--verbose",
			"--include-partial-messages",
			"--no-session-persistence",
			"--setting-sources", "user",
			"--settings", `{"disableAllHooks":true}`,
			"--strict-mcp-config",
			"--mcp-config", `{"mcpServers":{}}`,
			"--disable-slash-commands",
			"--tools", "",
			"--effort", "low",
		}
		// Map fast haiku requests onto Claude CLI's haiku alias when applicable.
		if strings.Contains(strings.ToLower(wire.Model), "haiku") {
			args = append(args, "--model", "haiku")
		}
		return args, append(baseEnv,
			"DISABLE_AUTOUPDATER=1",
			"ENABLE_CLAUDEAI_MCP_SERVERS=false",
			"CLAUDE_CODE_AUTO_CONNECT_IDE=0",
			"CLAUDE_CODE_IDE_SKIP_AUTO_INSTALL=1",
		), prompt
	case subCodex:
		args := []string{
			"exec",
			"--json",
			"--ephemeral",
			"--ignore-user-config",
			"--ignore-rules",
			"--skip-git-repo-check",
			"--sandbox", "read-only",
			"--color", "never",
			"-c", `model_reasoning_effort="low"`,
			"-",
		}
		return args, baseEnv, prompt
	case subAgy:
		args := []string{
			"--output-format", "stream-json",
			"--disable-slash-commands",
			"--effort", "low",
			"--print", prompt,
		}
		return args, baseEnv, ""
	case subOpenCode:
		args := []string{
			"run",
			"--format", "json",
			"--standalone",
			prompt,
		}
		return args, baseEnv, ""
	case subKiro:
		args := []string{
			"chat",
			"--output-format", "stream-json",
			"--trust-tools=",
			prompt,
		}
		return args, baseEnv, ""
	case subCursorCLI:
		args := []string{
			"-p",
			"--mode", "ask",
			"--output-format", "stream-json",
			"--stream-partial-output",
			prompt,
		}
		return args, baseEnv, ""
	case subGemini:
		args := []string{
			"-p", "",
			"--output-format", "stream-json",
		}
		return args, baseEnv, prompt
	default:
		return []string{"-p"}, baseEnv, prompt
	}
}

func cleanSubscriptionEnv(env []string) []string {
	out := make([]string, 0, len(env))
	for _, entry := range env {
		name, _, _ := strings.Cut(entry, "=")
		if name == "CLAUDECODE" || name == "CLAUDE_CODE_ENTRYPOINT" {
			continue
		}
		out = append(out, entry)
	}
	return out
}

func runCLICommand(
	ctx context.Context,
	binary string,
	args []string,
	dir string,
	env []string,
	stdin string,
	onLine func(string),
) (string, error) {
	cmd := exec.CommandContext(ctx, binary, args...)
	cmd.Dir = dir
	cmd.Env = env
	cmd.Stdin = strings.NewReader(stdin)

	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return "", err
	}
	if err := cmd.Start(); err != nil {
		return "", err
	}

	reader := bufio.NewReaderSize(stdout, 1<<20)
	for {
		line, readErr := reader.ReadString('\n')
		if len(line) > 0 && onLine != nil {
			onLine(strings.TrimRight(line, "\r\n"))
		}
		if readErr != nil {
			if !errors.Is(readErr, io.EOF) {
				_ = cmd.Wait()
				return stderr.String(), readErr
			}
			break
		}
	}
	waitErr := cmd.Wait()
	return stderr.String(), waitErr
}

// cliAccumulator collects streamed text deltas and final text from each
// subscription CLI's JSONL / stream-json output.
type cliAccumulator struct {
	sub      string
	onText   func(string)
	streamed strings.Builder
	final    string
	plain    strings.Builder
	errText  string
	// conversation is the ID agy saved the run under.
	conversation string
}

func (a *cliAccumulator) emitDelta(delta string) {
	if delta == "" {
		return
	}
	a.streamed.WriteString(delta)
	if a.onText != nil {
		a.onText(delta)
	}
}

func (a *cliAccumulator) text() string {
	if a.streamed.Len() > 0 {
		return a.streamed.String()
	}
	if a.final != "" {
		return a.final
	}
	return strings.TrimSpace(a.plain.String())
}

func (a *cliAccumulator) consumeLine(line string) {
	trimmed := strings.TrimSpace(line)
	if trimmed == "" {
		return
	}
	if !strings.HasPrefix(trimmed, "{") {
		if a.plain.Len() > 0 {
			a.plain.WriteByte('\n')
		}
		a.plain.WriteString(line)
		return
	}
	var obj map[string]any
	if err := json.Unmarshal([]byte(trimmed), &obj); err != nil {
		return
	}
	eventType, _ := obj["type"].(string)
	if eventType == "" {
		eventType, _ = obj["event"].(string)
	}

	switch a.sub {
	case subClaude, subCursorCLI:
		a.consumeClaude(eventType, obj)
	case subCodex:
		a.consumeCodex(eventType, obj)
	case subAgy:
		a.consumeAgy(eventType, obj)
	case subOpenCode:
		a.consumeOpenCode(eventType, obj)
	case subKiro:
		a.consumeKiro(eventType, obj)
	case subGemini:
		a.consumeGemini(eventType, obj)
	default:
		a.consumeGeneric(obj)
	}
}

func (a *cliAccumulator) consumeClaude(eventType string, obj map[string]any) {
	switch eventType {
	case "stream_event":
		ev, _ := obj["event"].(map[string]any)
		if ev == nil {
			return
		}
		if ev["type"] == "content_block_delta" {
			if delta, _ := ev["delta"].(map[string]any); delta != nil && delta["type"] == "text_delta" {
				if text, _ := delta["text"].(string); text != "" {
					a.emitDelta(text)
				}
			}
		}
	case "assistant":
		if isErr, _ := obj["is_api_error_message"].(bool); isErr {
			if msg, _ := obj["message"].(map[string]any); msg != nil {
				if extracted := extractContentBlocksText(msg["content"]); extracted != "" {
					a.errText = extracted
				}
			}
			return
		}
		if msg, _ := obj["message"].(map[string]any); msg != nil {
			if extracted := extractContentBlocksText(msg["content"]); extracted != "" {
				a.final = extracted
			}
		}
	case "result":
		if isErr, _ := obj["is_error"].(bool); isErr {
			if res, _ := obj["result"].(string); res != "" {
				a.errText = res
			}
			return
		}
		if res, _ := obj["result"].(string); res != "" && a.streamed.Len() == 0 {
			a.final = res
			if a.onText != nil {
				a.onText(res)
				a.streamed.WriteString(res)
			}
		}
	case "error":
		if msg := stringField(obj, "message", "error"); msg != "" {
			a.errText = msg
		}
	}
}

func (a *cliAccumulator) consumeCodex(eventType string, obj map[string]any) {
	switch eventType {
	case "item.delta", "agent_message_delta":
		if delta := stringField(obj, "delta", "text"); delta != "" {
			a.emitDelta(delta)
		}
	case "item.updated", "item.completed":
		item, _ := obj["item"].(map[string]any)
		if item == nil {
			return
		}
		itemType, _ := item["type"].(string)
		if itemType != "agent_message" && itemType != "message" {
			return
		}
		text, _ := item["text"].(string)
		if text == "" {
			text = extractContentBlocksText(item["content"])
		}
		if text == "" {
			return
		}
		if eventType == "item.updated" {
			prev := a.streamed.String()
			if strings.HasPrefix(text, prev) && len(text) > len(prev) {
				a.emitDelta(text[len(prev):])
			}
		} else {
			a.final = text
			prev := a.streamed.String()
			if prev == "" {
				a.emitDelta(text)
			} else if strings.HasPrefix(text, prev) && len(text) > len(prev) {
				a.emitDelta(text[len(prev):])
			}
		}
	case "error", "turn.failed":
		if msg := nestedErrorMessage(obj); msg != "" {
			a.errText = msg
		}
	}
}

func (a *cliAccumulator) consumeAgy(eventType string, obj map[string]any) {
	switch eventType {
	case "init":
		a.conversation, _ = obj["conversation_id"].(string)
	case "step_update":
		su, _ := obj["step_update"].(map[string]any)
		if su == nil {
			return
		}
		if stepType, _ := su["step_type"].(string); stepType == "agent_response" || stepType == "" {
			if delta := stringField(su, "text_delta", "delta", "text"); delta != "" {
				a.emitDelta(delta)
			}
		}
	case "text", "delta", "content_delta", "assistant_delta", "message_delta":
		if delta := stringField(obj, "delta", "text", "content"); delta != "" {
			a.emitDelta(delta)
		}
	case "stream_event":
		a.consumeClaude(eventType, obj)
	case "assistant", "message":
		if role, _ := obj["role"].(string); role != "" && role != "assistant" && role != "model" {
			return
		}
		if text := stringField(obj, "text", "content"); text != "" {
			if isDelta, _ := obj["delta"].(bool); isDelta {
				a.emitDelta(text)
			} else {
				a.final = text
			}
		} else if msg, _ := obj["message"].(map[string]any); msg != nil {
			if extracted := extractContentBlocksText(msg["content"]); extracted != "" {
				a.final = extracted
			}
		}
	case "result", "response", "done":
		target := obj
		if nested, _ := obj["result"].(map[string]any); nested != nil {
			target = nested
		}
		if status, _ := target["status"].(string); status != "" && status != "SUCCESS" && status != "success" && status != "ok" {
			if msg := nestedErrorMessage(target); msg != "" {
				a.errText = msg
			} else {
				a.errText = "Antigravity returned status " + status
			}
			return
		}
		if res := stringField(target, "response", "result", "text", "output"); res != "" {
			a.final = res
			if a.streamed.Len() == 0 {
				a.emitDelta(res)
			}
		}
	case "error":
		if msg := nestedErrorMessage(obj); msg != "" {
			a.errText = msg
		}
	default:
		a.consumeGeneric(obj)
	}
}

func (a *cliAccumulator) consumeOpenCode(eventType string, obj map[string]any) {
	switch eventType {
	case "text":
		if part, _ := obj["part"].(map[string]any); part != nil {
			if text, _ := part["text"].(string); text != "" {
				a.emitDelta(text)
			}
			return
		}
		if text := stringField(obj, "text", "delta"); text != "" {
			a.emitDelta(text)
		}
	case "error":
		if msg := nestedErrorMessage(obj); msg != "" {
			a.errText = msg
		}
	}
}

func (a *cliAccumulator) consumeKiro(eventType string, obj map[string]any) {
	switch eventType {
	case "sessionUpdate":
		data, _ := obj["data"].(map[string]any)
		update, _ := data["update"].(map[string]any)
		if update == nil {
			return
		}
		if kind, _ := update["sessionUpdate"].(string); kind == "agent_message_chunk" {
			if content, _ := update["content"].(map[string]any); content != nil {
				if text, _ := content["text"].(string); text != "" {
					a.emitDelta(text)
				}
			}
		}
	case "runFinished":
		data, _ := obj["data"].(map[string]any)
		if data == nil {
			return
		}
		if status, _ := data["status"].(string); status != "" && status != "success" && status != "ok" {
			if msg := nestedErrorMessage(data); msg != "" {
				a.errText = msg
			} else {
				a.errText = "Kiro finished with status " + status
			}
			return
		}
		if text, _ := data["finalText"].(string); text != "" {
			a.final = text
			if a.streamed.Len() == 0 {
				a.emitDelta(text)
			}
		}
	case "error":
		if msg := nestedErrorMessage(obj); msg != "" {
			a.errText = msg
		}
	}
}

func (a *cliAccumulator) consumeGemini(eventType string, obj map[string]any) {
	switch eventType {
	case "message":
		role, _ := obj["role"].(string)
		if role != "assistant" && role != "model" {
			return
		}
		content, _ := obj["content"].(string)
		if content == "" {
			content = extractContentBlocksText(obj["content"])
		}
		if content == "" {
			return
		}
		if isDelta, _ := obj["delta"].(bool); isDelta {
			a.emitDelta(content)
		} else {
			a.final = content
			if a.streamed.Len() == 0 {
				a.emitDelta(content)
			}
		}
	case "result":
		if status, _ := obj["status"].(string); status == "error" {
			if msg := nestedErrorMessage(obj); msg != "" {
				a.errText = msg
			}
		}
		if res := stringField(obj, "response", "result", "text"); res != "" && a.streamed.Len() == 0 {
			a.final = res
			a.emitDelta(res)
		}
	case "error":
		if msg := nestedErrorMessage(obj); msg != "" {
			a.errText = msg
		}
	}
}

func (a *cliAccumulator) consumeGeneric(obj map[string]any) {
	if res := stringField(obj, "response", "result", "text"); res != "" {
		a.final = res
	}
}

func extractContentBlocksText(raw any) string {
	switch v := raw.(type) {
	case string:
		return v
	case []any:
		var b strings.Builder
		for _, item := range v {
			m, ok := item.(map[string]any)
			if !ok {
				continue
			}
			if t, _ := m["type"].(string); t == "" || t == "text" || t == "output_text" {
				if text, _ := m["text"].(string); text != "" {
					b.WriteString(text)
				}
			}
		}
		return b.String()
	}
	return ""
}

func stringField(obj map[string]any, keys ...string) string {
	for _, k := range keys {
		if s, ok := obj[k].(string); ok && s != "" {
			return s
		}
	}
	return ""
}

func nestedErrorMessage(obj map[string]any) string {
	if s := stringField(obj, "message", "error", "detail"); s != "" {
		return s
	}
	if errObj, ok := obj["error"].(map[string]any); ok {
		if s := stringField(errObj, "message", "detail", "code"); s != "" {
			return s
		}
	}
	return ""
}

func encodeClaudeWire(params anthropic.BetaMessageNewParams) (claudeWire, error) {
	raw, err := json.Marshal(params)
	if err != nil {
		return claudeWire{}, err
	}
	var wire claudeWire
	if err := json.Unmarshal(raw, &wire); err != nil {
		return claudeWire{}, err
	}
	return wire, nil
}

// buildCLIPrompt converts an Anthropic message request (system prompt,
// optional JSON schema, optional tools, and multi-turn conversation history)
// into a single clean text prompt for headless CLI invocation.
func buildCLIPrompt(wire claudeWire) (string, bool) {
	var b strings.Builder

	if sys := decodeSystemText(wire.System); sys != "" {
		b.WriteString("<system>\n")
		b.WriteString(sys)
		b.WriteString("\n</system>\n\n")
	}

	hasTools := len(wire.Tools) > 0
	if hasTools {
		b.WriteString("<tools>\n")
		b.WriteString("You do not have direct shell or filesystem tools in this mode. ")
		b.WriteString("Instead, you can call the Agentman tools listed below. ")
		b.WriteString("To call one or more tools, emit one XML block per call with valid JSON inside:\n")
		b.WriteString("<agentman_tool_call>{\"name\":\"TOOL_NAME\",\"input\":{...}}</agentman_tool_call>\n")
		b.WriteString("If you need tool results before answering, emit only the tool call block(s) and stop. ")
		b.WriteString("When you have everything needed to reply to the user, respond normally with plain text and no tool call blocks.\n\n")
		for _, tool := range wire.Tools {
			fmt.Fprintf(&b, "- %s: %s\n", tool.Name, tool.Description)
			if len(tool.InputSchema) > 0 {
				fmt.Fprintf(&b, "  schema: %s\n", string(tool.InputSchema))
			}
		}
		b.WriteString("</tools>\n\n")
	}

	if wire.OutputConfig != nil && wire.OutputConfig.Format != nil && len(wire.OutputConfig.Format.Schema) > 0 {
		b.WriteString("<output_schema>\n")
		b.WriteString("Reply with ONLY valid JSON matching this JSON Schema. Do not wrap in markdown code fences or add commentary:\n")
		b.Write(wire.OutputConfig.Format.Schema)
		b.WriteString("\n</output_schema>\n\n")
	}

	// Single simple user prompt: avoid noisy transcript wrapper.
	if len(wire.Messages) == 1 && wire.Messages[0].Role == "user" && !hasTools {
		b.WriteString(renderTurnContent(wire.Messages[0].Content))
		return b.String(), false
	}

	b.WriteString("<conversation>\n")
	for _, turn := range wire.Messages {
		role := strings.ToUpper(turn.Role)
		fmt.Fprintf(&b, "[%s]\n%s\n\n", role, renderTurnContent(turn.Content))
	}
	b.WriteString("</conversation>\n")
	b.WriteString("Respond as ASSISTANT to the latest message above.")
	return b.String(), hasTools
}

func decodeSystemText(raw json.RawMessage) string {
	if len(raw) == 0 || string(raw) == "null" {
		return ""
	}
	var plain string
	if json.Unmarshal(raw, &plain) == nil {
		return strings.TrimSpace(plain)
	}
	var blocks []struct {
		Text string `json:"text"`
	}
	if json.Unmarshal(raw, &blocks) == nil {
		var parts []string
		for _, blk := range blocks {
			if t := strings.TrimSpace(blk.Text); t != "" {
				parts = append(parts, t)
			}
		}
		return strings.Join(parts, "\n\n")
	}
	return ""
}

func renderTurnContent(raw json.RawMessage) string {
	if len(raw) == 0 || string(raw) == "null" {
		return ""
	}
	var plain string
	if json.Unmarshal(raw, &plain) == nil {
		return plain
	}
	var parts []claudePart
	if json.Unmarshal(raw, &parts) != nil {
		return string(raw)
	}
	var out []string
	for _, part := range parts {
		switch part.Type {
		case "text":
			if part.Text != "" {
				out = append(out, part.Text)
			}
		case "image":
			out = append(out, "[image attached]")
		case "tool_use":
			in := string(part.Input)
			if in == "" {
				in = "{}"
			}
			out = append(out, fmt.Sprintf("<agentman_tool_call>{\"name\":%q,\"input\":%s}</agentman_tool_call>", part.Name, in))
		case "tool_result":
			body := renderToolResultContent(part.Content)
			tag := "tool_result"
			if part.IsError {
				tag = "tool_error"
			}
			out = append(out, fmt.Sprintf("<%s id=%q>\n%s\n</%s>", tag, part.ToolUseID, body, tag))
		}
	}
	return strings.Join(out, "\n")
}

func renderToolResultContent(raw json.RawMessage) string {
	if len(raw) == 0 || string(raw) == "null" {
		return ""
	}
	var plain string
	if json.Unmarshal(raw, &plain) == nil {
		return plain
	}
	var parts []claudePart
	if json.Unmarshal(raw, &parts) == nil {
		var out []string
		for _, p := range parts {
			if p.Type == "text" && p.Text != "" {
				out = append(out, p.Text)
			} else if p.Type == "image" {
				out = append(out, "[image]")
			}
		}
		return strings.Join(out, "\n")
	}
	return string(raw)
}

type parsedToolCall struct {
	Name  string          `json:"name"`
	Input json.RawMessage `json:"input"`
}

var toolCallBlockRe = regexp.MustCompile(`(?s)<agentman_tool_call>\s*(\{.*?\})\s*</agentman_tool_call>`)

func extractToolCalls(text string) (string, []parsedToolCall) {
	matches := toolCallBlockRe.FindAllStringSubmatch(text, -1)
	if len(matches) == 0 {
		return strings.TrimSpace(text), nil
	}
	var calls []parsedToolCall
	for _, match := range matches {
		var call parsedToolCall
		if json.Unmarshal([]byte(match[1]), &call) == nil && call.Name != "" {
			if len(call.Input) == 0 || string(call.Input) == "null" {
				call.Input = json.RawMessage("{}")
			}
			calls = append(calls, call)
		}
	}
	cleaned := strings.TrimSpace(toolCallBlockRe.ReplaceAllString(text, ""))
	return cleaned, calls
}

func buildBetaMessage(modelName, text string, calls []parsedToolCall) (*anthropic.BetaMessage, error) {
	content := []map[string]any{}
	if text != "" {
		content = append(content, map[string]any{"type": "text", "text": text})
	}
	for i, call := range calls {
		input := call.Input
		if len(input) == 0 || string(input) == "null" {
			input = json.RawMessage("{}")
		}
		content = append(content, map[string]any{
			"type":  "tool_use",
			"id":    fmt.Sprintf("sub_call_%d", i+1),
			"name":  call.Name,
			"input": input,
		})
	}
	stop := "end_turn"
	if len(calls) > 0 {
		stop = "tool_use"
	}
	raw, err := json.Marshal(map[string]any{
		"id":            "msg_subscription",
		"type":          "message",
		"role":          "assistant",
		"model":         modelName,
		"content":       content,
		"stop_reason":   stop,
		"stop_sequence": nil,
		"usage":         map[string]any{"input_tokens": 0, "output_tokens": 0},
	})
	if err != nil {
		return nil, err
	}
	var message anthropic.BetaMessage
	if err := json.Unmarshal(raw, &message); err != nil {
		return nil, err
	}
	return &message, nil
}

func cloneSubscriptionOptions(in []protocol.SubscriptionOption) []protocol.SubscriptionOption {
	return slices.Clone(in)
}
