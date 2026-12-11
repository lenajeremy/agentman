package manager

import (
	"context"
	"strings"
	"sync"
	"testing"

	"github.com/anthropics/anthropic-sdk-go"

	"github.com/lenajeremy/agentman/internal/protocol"
)

func TestSubscriptionWorksWithoutAPIKeyAndLetsUserPick(t *testing.T) {
	var mu sync.Mutex
	var usedSubs []string

	dir := t.TempDir()
	sec := &memorySecrets{values: map[string]string{}}
	agents := &fakeAgents{}

	m, err := New(Config{
		Dir:     dir,
		Secrets: sec,
		Agents:  agents,
		DetectSubscriptions: func() []protocol.SubscriptionOption {
			return []protocol.SubscriptionOption{
				{ID: subClaude, Name: "Claude Code", Available: true},
				{ID: subCodex, Name: "Codex", Available: true},
				{ID: subAgy, Name: "Antigravity", Available: false},
				{ID: subGemini, Name: "Gemini CLI", Available: false},
			}
		},
		NewSubscriptionModel: func(sub string) Model {
			return modelFunc(func(ctx context.Context, params anthropic.BetaMessageNewParams, onText func(string)) (*anthropic.BetaMessage, error) {
				mu.Lock()
				usedSubs = append(usedSubs, sub)
				mu.Unlock()
				return buildBetaMessage(string(params.Model), "Commit from "+sub, nil)
			})
		},
	})
	if err != nil {
		t.Fatalf("New: %v", err)
	}

	// Auto-picks first available subscription without needing any API key.
	if !m.On() {
		t.Fatal("expected manager to be On with an available subscription and no API key")
	}
	settings := m.Handle(context.Background(), protocol.Request{Type: protocol.ReqManagerSettings})
	if !settings.ManagerSettings.KeySet || settings.ManagerSettings.ActiveSubscription != subClaude {
		t.Fatalf("settings = %+v, want KeySet=true ActiveSubscription=claude", settings.ManagerSettings)
	}
	if len(settings.ManagerSettings.Subscriptions) != 4 {
		t.Fatalf("subscriptions = %+v, want 4 options", settings.ManagerSettings.Subscriptions)
	}

	msg, err := m.CommitMessage(context.Background(), "diff --git a/a.go b/a.go\n+hello\n")
	if err != nil || msg != "Commit from claude" {
		t.Fatalf("CommitMessage (auto) = %q, %v", msg, err)
	}

	// User picks Codex subscription explicitly.
	next := *settings.ManagerSettings
	next.Subscription = subCodex
	saved := m.Handle(context.Background(), protocol.Request{Type: protocol.ReqManagerSetSettings, Manager: &next})
	if saved.Type != protocol.EvtManagerSettings {
		t.Fatalf("setSettings = %+v", saved)
	}
	if saved.ManagerSettings.ActiveSubscription != subCodex || !saved.ManagerSettings.KeySet {
		t.Fatalf("after switching to codex: %+v", saved.ManagerSettings)
	}

	msg, err = m.CommitMessage(context.Background(), "diff --git a/a.go b/a.go\n+world\n")
	if err != nil || msg != "Commit from codex" {
		t.Fatalf("CommitMessage (codex) = %q, %v", msg, err)
	}

	// User switches explicitly to API key mode with no key set -> needs_key.
	next = *saved.ManagerSettings
	next.Subscription = subAPIKey
	apiOnly := m.Handle(context.Background(), protocol.Request{Type: protocol.ReqManagerSetSettings, Manager: &next})
	if apiOnly.ManagerSettings.KeySet || apiOnly.ManagerSettings.ActiveSubscription != "" {
		t.Fatalf("api_key mode without key = %+v", apiOnly.ManagerSettings)
	}
	if apiOnly.ManagerStatus.State != "needs_key" {
		t.Fatalf("status = %+v, want needs_key", apiOnly.ManagerStatus)
	}

	// Reload from disk preserves chosen subscription.
	next.Subscription = subCodex
	m.Handle(context.Background(), protocol.Request{Type: protocol.ReqManagerSetSettings, Manager: &next})
	reloaded, err := New(Config{
		Dir:     dir,
		Secrets: sec,
		Agents:  agents,
		DetectSubscriptions: func() []protocol.SubscriptionOption {
			return []protocol.SubscriptionOption{
				{ID: subClaude, Name: "Claude Code", Available: true},
				{ID: subCodex, Name: "Codex", Available: true},
			}
		},
	})
	if err != nil {
		t.Fatalf("reloaded New: %v", err)
	}
	if got := reloaded.currentSettings(); got.Subscription != subCodex || got.ActiveSubscription != subCodex {
		t.Fatalf("reloaded settings = %+v, want codex", got)
	}

	mu.Lock()
	defer mu.Unlock()
	if len(usedSubs) != 2 || usedSubs[0] != subClaude || usedSubs[1] != subCodex {
		t.Fatalf("usedSubs = %v, want [claude codex]", usedSubs)
	}
}

func TestCLIModelParsesAllSubscriptionStreamsAndTools(t *testing.T) {
	cases := []struct {
		name      string
		sub       string
		lines     []string
		wantText  string
		wantDelta string
	}{
		{
			name: "claude stream deltas",
			sub:  subClaude,
			lines: []string{
				`{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello "}}}`,
				`{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"world"}}}`,
				`{"type":"result","is_error":false,"result":"Hello world"}`,
			},
			wantText:  "Hello world",
			wantDelta: "Hello world",
		},
		{
			name: "codex jsonl agent_message",
			sub:  subCodex,
			lines: []string{
				`{"type":"thread.started","thread_id":"t1"}`,
				`{"type":"item.updated","item":{"type":"agent_message","text":"Part 1"}}`,
				`{"type":"item.completed","item":{"type":"agent_message","text":"Part 1 and 2"}}`,
			},
			wantText:  "Part 1 and 2",
			wantDelta: "Part 1 and 2",
		},
		{
			name: "agy stream json",
			sub:  subAgy,
			lines: []string{
				`{"type":"delta","delta":"Guide "}`,
				`{"type":"delta","delta":"ready"}`,
				`{"type":"result","status":"SUCCESS","response":"Guide ready"}`,
			},
			wantText:  "Guide ready",
			wantDelta: "Guide ready",
		},
		{
			name: "gemini stream json",
			sub:  subGemini,
			lines: []string{
				`{"type":"message","role":"assistant","content":"Hi ","delta":true}`,
				`{"type":"message","role":"assistant","content":"there","delta":true}`,
				`{"type":"result","status":"success"}`,
			},
			wantText:  "Hi there",
			wantDelta: "Hi there",
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var deltas strings.Builder
			m := &cliModel{
				sub:    tc.sub,
				binary: "/fake/" + tc.sub,
				run: func(ctx context.Context, binary string, args []string, dir string, env []string, stdin string, onLine func(string)) (string, error) {
					for _, line := range tc.lines {
						onLine(line)
					}
					return "", nil
				},
			}
			msg, err := m.Stream(context.Background(), anthropic.BetaMessageNewParams{
				Model:     anthropic.Model(defaultModel),
				MaxTokens: 200,
				Messages:  []anthropic.BetaMessageParam{anthropic.NewBetaUserMessage(anthropic.NewBetaTextBlock("test"))},
			}, func(d string) { deltas.WriteString(d) })
			if err != nil {
				t.Fatalf("Stream: %v", err)
			}
			if got := replyText(msg); got != tc.wantText {
				t.Fatalf("replyText = %q, want %q", got, tc.wantText)
			}
			if deltas.String() != tc.wantDelta {
				t.Fatalf("deltas = %q, want %q", deltas.String(), tc.wantDelta)
			}
		})
	}
}

func TestCLIModelBridgesToolCalls(t *testing.T) {
	m := &cliModel{
		sub:    subClaude,
		binary: "/fake/claude",
		run: func(ctx context.Context, binary string, args []string, dir string, env []string, stdin string, onLine func(string)) (string, error) {
			if !strings.Contains(stdin, "list_agents") {
				t.Errorf("expected tool definition in prompt, got:\n%s", stdin)
			}
			onLine(`{"type":"result","is_error":false,"result":"Let me check.\n<agentman_tool_call>{\"name\":\"list_agents\",\"input\":{\"all\":true}}</agentman_tool_call>"}`)
			return "", nil
		},
	}
	msg, err := m.Stream(context.Background(), anthropic.BetaMessageNewParams{
		Model:     anthropic.Model(defaultModel),
		MaxTokens: 200,
		Tools:     toolsOnce(),
		Messages:  []anthropic.BetaMessageParam{anthropic.NewBetaUserMessage(anthropic.NewBetaTextBlock("who is running?"))},
	}, nil)
	if err != nil {
		t.Fatalf("Stream: %v", err)
	}
	if msg.StopReason != anthropic.BetaStopReasonToolUse {
		t.Fatalf("StopReason = %q, want tool_use", msg.StopReason)
	}
	if got := replyText(msg); got != "Let me check." {
		t.Fatalf("replyText = %q, want %q", got, "Let me check.")
	}
	var foundTool bool
	for _, blk := range msg.Content {
		if use, ok := blk.AsAny().(anthropic.BetaToolUseBlock); ok && use.Name == "list_agents" {
			foundTool = true
		}
	}
	if !foundTool {
		t.Fatalf("expected list_agents tool_use block in %+v", msg.Content)
	}
}

func TestCLIModelParsesRealAgyEventsAndSetsInternalEnv(t *testing.T) {
	var gotArgs []string
	var gotEnv []string
	m := &cliModel{
		sub:    subAgy,
		binary: "/bin/echo",
		run: func(_ context.Context, _ string, args []string, _ string, env []string, _ string, onLine func(string)) (string, error) {
			gotArgs = args
			gotEnv = env
			onLine(`{"event":"step_update","step_update":{"step_type":"agent_response","text_delta":"Hel"}}`)
			onLine(`{"event":"step_update","step_update":{"step_type":"agent_response","text_delta":"lo"}}`)
			onLine(`{"event":"result","result":{"status":"SUCCESS","response":"Hello"}}`)
			return "", nil
		},
	}
	var streamed strings.Builder
	msg, err := m.Stream(context.Background(), anthropic.BetaMessageNewParams{
		Model:     anthropic.Model(defaultModel),
		MaxTokens: 100,
		Messages:  []anthropic.BetaMessageParam{anthropic.NewBetaUserMessage(anthropic.NewBetaTextBlock("hi"))},
	}, func(delta string) { streamed.WriteString(delta) })
	if err != nil {
		t.Fatalf("Stream: %v", err)
	}
	if replyText(msg) != "Hello" || streamed.String() != "Hello" {
		t.Fatalf("got text=%q streamed=%q, want Hello", replyText(msg), streamed.String())
	}
	if !strings.Contains(strings.Join(gotArgs, " "), "--print") {
		t.Fatalf("expected --print in agy args, got %v", gotArgs)
	}
	foundInternal := false
	for _, kv := range gotEnv {
		if kv == "AGENTMAN_INTERNAL=1" {
			foundInternal = true
		}
	}
	if !foundInternal {
		t.Fatalf("expected AGENTMAN_INTERNAL=1 in env")
	}
}

func TestAutoSubscriptionFailsOverOnBillingOrAuthError(t *testing.T) {
	dir := t.TempDir()
	var tried []string
	mgr, err := New(Config{
		Dir:     dir,
		Secrets: &memorySecrets{values: map[string]string{}},
		Agents:  &fakeAgents{},
		DetectSubscriptions: func() []protocol.SubscriptionOption {
			return []protocol.SubscriptionOption{
				{ID: "claude", Name: "Claude Code", Available: true},
				{ID: "codex", Name: "Codex", Available: true},
			}
		},
		NewSubscriptionModel: func(sub string) Model {
			return modelFunc(func(_ context.Context, _ anthropic.BetaMessageNewParams, onText func(string)) (*anthropic.BetaMessage, error) {
				tried = append(tried, sub)
				if sub == "claude" {
					return nil, &subscriptionError{Sub: "claude", Detail: "payment is past due (oauth_not_allowed_for_organization)"}
				}
				if onText != nil {
					onText("ok from codex")
				}
				return buildBetaMessage(defaultModel, "ok from codex", nil)
			})
		},
	})
	if err != nil {
		t.Fatalf("New: %v", err)
	}
	m, err := mgr.model(context.Background())
	if err != nil {
		t.Fatalf("model: %v", err)
	}
	msg, err := m.Stream(context.Background(), anthropic.BetaMessageNewParams{
		Model:     anthropic.Model(defaultModel),
		MaxTokens: 100,
		Messages:  []anthropic.BetaMessageParam{anthropic.NewBetaUserMessage(anthropic.NewBetaTextBlock("yo"))},
	}, nil)
	if err != nil {
		t.Fatalf("expected failover to codex, got error: %v", err)
	}
	if replyText(msg) != "ok from codex" {
		t.Fatalf("replyText = %q, want ok from codex", replyText(msg))
	}
	if got := mgr.currentSettings().ActiveSubscription; got != "codex" {
		t.Fatalf("ActiveSubscription = %q, want codex", got)
	}
	if len(tried) != 2 || tried[0] != "claude" || tried[1] != "codex" {
		t.Fatalf("tried = %v, want [claude codex]", tried)
	}
}

func TestCLIModelParsesOpenCodeAndKiroStreams(t *testing.T) {
	oc := &cliModel{
		sub:    subOpenCode,
		binary: "/bin/echo",
		run: func(_ context.Context, _ string, _ []string, _ string, _ []string, _ string, onLine func(string)) (string, error) {
			onLine(`{"type":"step_start","part":{"type":"step-start"}}`)
			onLine(`{"type":"text","part":{"type":"text","text":"OpenCode OK"}}`)
			return "", nil
		},
	}
	msg, err := oc.Stream(context.Background(), anthropic.BetaMessageNewParams{
		Model:     anthropic.Model(defaultModel),
		MaxTokens: 100,
		Messages:  []anthropic.BetaMessageParam{anthropic.NewBetaUserMessage(anthropic.NewBetaTextBlock("hi"))},
	}, nil)
	if err != nil || replyText(msg) != "OpenCode OK" {
		t.Fatalf("opencode = (%q, %v), want OpenCode OK", replyText(msg), err)
	}

	kiro := &cliModel{
		sub:    subKiro,
		binary: "/bin/echo",
		run: func(_ context.Context, _ string, _ []string, _ string, _ []string, _ string, onLine func(string)) (string, error) {
			onLine(`{"type":"sessionUpdate","data":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Kiro "}}}}`)
			onLine(`{"type":"sessionUpdate","data":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"OK"}}}}`)
			onLine(`{"type":"runFinished","data":{"status":"success","finalText":"Kiro OK"}}`)
			return "", nil
		},
	}
	msg, err = kiro.Stream(context.Background(), anthropic.BetaMessageNewParams{
		Model:     anthropic.Model(defaultModel),
		MaxTokens: 100,
		Messages:  []anthropic.BetaMessageParam{anthropic.NewBetaUserMessage(anthropic.NewBetaTextBlock("hi"))},
	}, nil)
	if err != nil || replyText(msg) != "Kiro OK" {
		t.Fatalf("kiro = (%q, %v), want Kiro OK", replyText(msg), err)
	}
}

type modelFunc func(ctx context.Context, params anthropic.BetaMessageNewParams, onText func(string)) (*anthropic.BetaMessage, error)

func (f modelFunc) Stream(ctx context.Context, params anthropic.BetaMessageNewParams, onText func(string)) (*anthropic.BetaMessage, error) {
	return f(ctx, params, onText)
}
