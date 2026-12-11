package source

import (
	"context"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/tmux"
)

// The fixture is a real capture of `agy` mid-reply, taken from tmux with
// scrollback while a 1,200-word answer was being written.
func midTurnPane(t *testing.T) string {
	t.Helper()
	raw, err := os.ReadFile("testdata/antigravity-pane-midturn.txt")
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

// This is the whole point: agy writes nothing to disk until the turn ends, so
// without reading the pane there is no reply to show at all.
func TestAntigravityPartialReplyReadsTheAnswerBeingWritten(t *testing.T) {
	got := antigravityPartialReply(midTurnPane(t))
	if got == "" {
		t.Fatal("no reply extracted from a pane that is visibly writing one")
	}
	if !strings.Contains(got, "Every database management system") {
		t.Errorf("the answer's opening is missing:\n%s", got)
	}
	if !strings.Contains(got, "B-Trees vs. LSM-Trees") {
		t.Errorf("the answer's heading is missing:\n%s", got)
	}
}

// The prompt is echoed above the reply. Including it would show the user
// their own message back, inside the agent's answer.
func TestAntigravityPartialReplyLeavesOutThePrompt(t *testing.T) {
	got := antigravityPartialReply(midTurnPane(t))
	if strings.Contains(got, "Write 1200 words comparing") {
		t.Errorf("the echoed prompt leaked into the reply:\n%s", got)
	}
}

// Everything the interface draws around the answer: the composer pinned at
// the bottom, the status bar, the spinner, and the collapsed reasoning
// summary, none of which the transcript records either.
func TestAntigravityPartialReplyStripsTheInterface(t *testing.T) {
	got := antigravityPartialReply(midTurnPane(t))
	for _, chrome := range []string{
		"esc to cancel",
		"? for shortcuts",
		"Thought for",
		"Gemini 3.8 Flash",
	} {
		if strings.Contains(got, chrome) {
			t.Errorf("%q survived into the reply:\n%s", chrome, got)
		}
	}
	for _, line := range strings.Split(got, "\n") {
		if isAntigravitySpinner(strings.TrimSpace(line)) {
			t.Errorf("a spinner line survived: %q", line)
		}
	}
}

// The reply is indented by two spaces in the pane. Left in, every line of
// every streamed answer would render as an indented code block.
func TestAntigravityPartialReplyRemovesThePaneIndent(t *testing.T) {
	got := antigravityPartialReply(midTurnPane(t))
	for _, line := range strings.Split(got, "\n") {
		if strings.HasPrefix(line, "  ") {
			t.Errorf("a line kept its pane indent, which reads as code: %q", line)
		}
	}
}

// An idle pane shows the last finished answer, which the transcript already
// carries. Treating that as a new partial would re-send every reply forever.
func TestAntigravityPartialReplyIsEmptyWithNoTurnRunning(t *testing.T) {
	idle := strings.Join([]string{
		"  Antigravity CLI 1.2.12",
		"",
		strings.Repeat("─", 78),
		">",
		strings.Repeat("─", 78),
		"? for shortcuts                                          Gemini 3.8 Flash · high",
	}, "\n")
	if got := antigravityPartialReply(idle); got != "" {
		t.Errorf("extracted %q from a pane with no turn running", got)
	}
}

// A rule the agent wrote is part of the answer; the one the interface draws
// is not. They are told apart by indentation, because the agent's is indented
// with the rest of its text.
func TestAntigravityRuleTestOnlyMatchesTheInterfaces(t *testing.T) {
	if !isAntigravityRule(strings.Repeat("─", 60)) {
		t.Error("a full-width rule was not recognised as interface chrome")
	}
	if isAntigravityRule("──") {
		t.Error("a short run of dashes was taken for a full-width rule")
	}
	if isAntigravityRule("── heading ──") {
		t.Error("text between dashes was taken for a rule")
	}
}

// After a tool call the model writes its reply to the call's result beneath
// the call's row. That reply streams too, without the row, the thinking
// summary, the spinner or the tip around it. Captured mid-reply on 1.2.17.
func TestAntigravityPartialReplyAfterAToolCall(t *testing.T) {
	raw, err := os.ReadFile("testdata/antigravity-pane-stream-after-tool.txt")
	if err != nil {
		t.Fatal(err)
	}
	got := antigravityPartialReply(string(raw))
	if !strings.HasPrefix(got, "The ls command executed successfully") ||
		!strings.HasSuffix(got, "### The Case for Disposable Research Wo") {
		t.Errorf("reply:\n%s", got)
	}
	for _, chrome := range []string{"● Bash", "Thought for", "Tip:", "Initial focus", "esc to cancel", "Run the shell command"} {
		if strings.Contains(got, chrome) {
			t.Errorf("%q survived into the reply:\n%s", chrome, got)
		}
	}
}

// A tool call drawn with nothing after it yet is not a reply, however much
// is drawn around it: its wrapped tail, a spinner, a subagent's status row
// beneath the prompt.
func TestAntigravityPartialReplyIsEmptyAfterABareToolCall(t *testing.T) {
	raw, err := os.ReadFile("testdata/antigravity-pane-stream-tool-row-only.txt")
	if err != nil {
		t.Fatal(err)
	}
	if got := antigravityPartialReply(string(raw)); got != "" {
		t.Errorf("extracted %q", got)
	}
}

// agyFollow follows a pane-backed session whose transcript is path and whose
// pane shows whatever pane() returns.
func agyFollow(t *testing.T, lines []string, pane func() string) (*AntigravitySource, string, string, chan []protocol.Message, func()) {
	t.Helper()
	home := t.TempDir()
	path := writeAntigravityConversation(t, home, agConversation, lines...)
	tmuxPane := tmux.Session{Name: "agentman-antigravity-1-a", PanePID: 900, Cwd: "/work/ws1"}
	s := newTestAntigravity(t, home, 900, map[int]antigravityProcess{
		900: {cwd: "/work/ws1", conversations: []string{agConversation}},
	}, tmuxPane)
	s.captureScrollback = func(context.Context, string, int) (string, error) { return pane(), nil }
	id := "antigravity:tmux-agentman-antigravity-1-a"
	discoverAntigravity(t, s)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	out := make(chan []protocol.Message, 16)
	done := make(chan error, 1)
	go func() { done <- s.Follow(ctx, id, out) }()
	return s, path, id, out, func() { cancel(); <-done }
}

func nextStreamBatch(t *testing.T, out chan []protocol.Message) []protocol.Message {
	t.Helper()
	select {
	case batch := <-out:
		return batch
	case <-time.After(3 * time.Second):
		t.Fatal("nothing streamed")
		return nil
	}
}

const agStreamingPane = "> list the files\n\n  There are three files here:\n" +
	"────────────────────────────────────────\n>\n────────────────────────────────────────\n" +
	"esc to cancel                                   Gemini 3.8 Flash · high\n"

// A preview whose step lands with no text — the model went on to call a tool
// — is taken back, so it does not stay in the feed as a reply nobody wrote.
func TestAntigravityTakesBackAPreviewNoRecordReplaces(t *testing.T) {
	var mu sync.Mutex
	pane := agStreamingPane
	_, path, _, out, stop := agyFollow(t, []string{agLinePrompt}, func() string {
		mu.Lock()
		defer mu.Unlock()
		return pane
	})
	defer stop()

	preview := nextStreamBatch(t, out)
	if len(preview) != 1 || preview[0].ID != "s000001" || preview[0].Text != "There are three files here:" {
		t.Fatalf("preview = %+v", preview)
	}

	mu.Lock()
	pane = strings.Replace(agStreamingPane, "  There are three files here:\n", "● Bash(ls -la) (ctrl+o to expand)\n", 1)
	mu.Unlock()
	file, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	file.WriteString(agLineCall + "\n")
	file.Close()

	batch := nextStreamBatch(t, out)
	var call, withdrawn bool
	for _, m := range batch {
		call = call || (m.ID == "s000002" && m.Tool != nil)
		withdrawn = withdrawn || (m.ID == "s000001" && m.Text == "" && m.Role == protocol.RoleAssistant)
	}
	if !call || !withdrawn {
		t.Errorf("batch = %+v", batch)
	}
}

// A prompt followed by a system message — a subagent's or a background task's
// news, delivered with it — is still a turn whose reply is being written.
func TestAntigravityStreamsAfterASystemMessage(t *testing.T) {
	system := `{"step_index": 1, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE", "created_at": "2026-09-27T17:02:00Z", "content": "<SYSTEM_MESSAGE>[Notice] All your subagents and background tasks have been stopped</SYSTEM_MESSAGE>"}`
	_, _, _, out, stop := agyFollow(t, []string{agLinePrompt, system}, func() string { return agStreamingPane })
	defer stop()
	if batch := nextStreamBatch(t, out); len(batch) != 1 || batch[0].ID != "s000002" {
		t.Errorf("batch = %+v", batch)
	}
}

// The transcript can wait for a response that is never coming — a turn
// interrupted with Esc writes nothing. The pane is the evidence: idle, it
// holds the last finished answer, which must not stream as a new one.
func TestAntigravityDoesNotStreamFromAnIdlePane(t *testing.T) {
	idle := strings.Replace(agStreamingPane, "esc to cancel", "? for shortcuts", 1)
	_, _, _, out, stop := agyFollow(t, []string{agLinePrompt}, func() string { return idle })
	defer stop()
	select {
	case batch := <-out:
		t.Errorf("streamed %+v from an idle pane", batch)
	case <-time.After(4 * followInterval):
	}
}

// Multi-paragraph prompts (handoff envelopes, side chats, forks, mention
// context) contain blank lines between paragraphs. While agy is thinking,
// indented continuation lines after the first blank line must never be scraped
// as a streaming assistant reply; once agy starts writing its answer, only the
// answer streams.
func TestAntigravityPartialReplyNeverLeaksMultiParagraphHandoffPrompt(t *testing.T) {
	prompt := strings.Join([]string{
		`<agentman-handoff from="claude" to="antigravity" mode="full">`,
		`You (Antigravity) are taking over an in-progress conversation ("Auth") handed off from Claude Code in the same workspace.`,
		`Continue seamlessly from the context below without repeating already-completed work.`,
		``,
		`<workspace_state>`,
		`Branch: feat/in-place-provider-handoff`,
		`</workspace_state>`,
		``,
		`<carried_context>`,
		`User: Audit OAuth token refresh`,
		``,
		`Assistant: Checked token.go and found the retry lock.`,
		`</carried_context>`,
		`</agentman-handoff>`,
		``,
		`hey dude`,
	}, "\n")

	echoedPrompt := strings.Join([]string{
		strings.Repeat("─", 60),
		`> <agentman-handoff from="claude" to="antigravity" mode="full">`,
		`  You (Antigravity) are taking over an in-progress conversation ("Auth") handed off from Claude Code in the same workspace.`,
		`  Continue seamlessly from the context below without repeating already-completed work.`,
		``,
		`  <workspace_state>`,
		`  Branch: feat/in-place-provider-handoff`,
		`  </workspace_state>`,
		``,
		`  <carried_context>`,
		`  User: Audit OAuth token refresh`,
		``,
		`  Assistant: Checked token.go and found the retry lock.`,
		`  </carried_context>`,
		`  </agentman-handoff>`,
		``,
		`  hey dude`,
	}, "\n")
	footer := "\n" + strings.Repeat("─", 60) + "\n>\n" + strings.Repeat("─", 60) + "\nesc to cancel                                   Gemini 3.8 Flash · high\n"

	// 1. Still thinking (spinner only, no reply yet): must return "".
	thinkingPane := echoedPrompt + "\n\n  ⣷ Generating…" + footer
	if got := antigravityPartialReplyWithPrompt(thinkingPane, prompt); got != "" {
		t.Fatalf("leaked prompt while thinking (with prompt): %q", got)
	}
	if got := antigravityPartialReply(thinkingPane); got != "" {
		t.Fatalf("leaked prompt while thinking (standalone): %q", got)
	}

	// 2. Direct reply without a Thought block: only the reply streams.
	directReplyPane := echoedPrompt + "\n\n  Hey. Ready when you are — what are we working on?" + footer
	if got := antigravityPartialReplyWithPrompt(directReplyPane, prompt); got != "Hey. Ready when you are — what are we working on?" {
		t.Fatalf("direct reply = %q", got)
	}
	if got := antigravityPartialReply(directReplyPane); got != "Hey. Ready when you are — what are we working on?" {
		t.Fatalf("direct reply (standalone) = %q", got)
	}

	// 3. Reply after a Thought block: only the reply streams.
	thoughtReplyPane := echoedPrompt + "\n\n▸ Thought for 3s\n  Checking handoff context...\n  Hey. Ready when you are." + footer
	if got := antigravityPartialReplyWithPrompt(thoughtReplyPane, prompt); got != "Hey. Ready when you are." {
		t.Fatalf("thought reply = %q", got)
	}

	// 4. Scrollback clipped top of prompt so only an older prompt + clipped tail remain: must not leak.
	clippedPane := strings.Join([]string{
		"> older prompt",
		"",
		"  <carried_context>",
		"  User: Audit OAuth token refresh",
		"  Assistant: Checked token.go and found the retry lock.",
		"  </carried_context>",
		"  </agentman-handoff>",
		"  hey dude",
		"  ⣷ Generating…",
	}, "\n") + footer
	if got := antigravityPartialReplyWithPrompt(clippedPane, prompt); got != "" {
		t.Fatalf("leaked scrollback-clipped prompt tail: %q", got)
	}

	// 5. Short reply that happens to be a substring of a single-line prompt still streams cleanly.
	shortPrompt := "Reply with just the word yes"
	shortPane := "> Reply with just the word yes\n\n  yes" + footer
	if got := antigravityPartialReplyWithPrompt(shortPane, shortPrompt); got != "yes" {
		t.Fatalf("short reply suppressed unexpectedly: %q", got)
	}

	// 6. End-to-end Follow with a wrapped handoff USER_INPUT: zero bogus stream while thinking,
	//    then streams only the real reply once agy draws it.
	var mu sync.Mutex
	pane := thinkingPane
	userStep := `{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-09-27T17:01:00Z","content":"<USER_REQUEST>\n` +
		strings.NewReplacer(`\`, `\\`, `"`, `\"`, "\n", `\n`).Replace(prompt) + `\n</USER_REQUEST>"}`
	_, _, _, out, stop := agyFollow(t, []string{userStep}, func() string {
		mu.Lock()
		defer mu.Unlock()
		return pane
	})
	defer stop()

	select {
	case batch := <-out:
		t.Fatalf("emitted raw handoff prompt while thinking: %+v", batch)
	case <-time.After(3 * followInterval):
	}

	mu.Lock()
	pane = directReplyPane
	mu.Unlock()

	reply := nextStreamBatch(t, out)
	if len(reply) != 1 || reply[0].ID != "s000001" || reply[0].Text != "Hey. Ready when you are — what are we working on?" {
		t.Fatalf("streamed reply = %+v", reply)
	}

	// 7. firstAntigravityRequest strips <agentman-handoff> so session titles show "hey dude".
	home := t.TempDir()
	transcriptPath := writeAntigravityConversation(t, home, agConversation, userStep)
	if name := firstAntigravityRequest(transcriptPath); name != "hey dude" {
		t.Fatalf("firstAntigravityRequest = %q, want %q", name, "hey dude")
	}
}

// A short 1-line thought summary (that does not truncate with "...") and
// wrapped continuation lines of a Braille spinner must never stream as
// assistant text — otherwise every consecutive tool call emits a false preview
// that immediately has to be withdrawn.
func TestAntigravityPartialReplySkipsShortThoughtSummaryAndWrappedSpinner(t *testing.T) {
	footer := "\n" + strings.Repeat("─", 60) + "\n>\n" + strings.Repeat("─", 60) + "\nesc to cancel                                   Gemini 3.8 Flash · high\n"
	shortThought := strings.Join([]string{
		"● Bash(git commit -m 'Fix') (ctrl+o to expand)",
		"  ⎿  [feat/in-place-provider-handoff 2ad9a3bc] Fix",
		"     22 files changed, 981 insertions(+)",
		"",
		"▸ Thought for 2s",
		"  Now commit the staged changes.",
		"",
		"⣟  Running git commit with a very long status line that wraps",
		"  onto a second indented line in tmux",
	}, "\n") + footer

	if got := antigravityPartialReply(shortThought); got != "" {
		t.Fatalf("leaked short thought summary, tool output continuation, or wrapped spinner: %q", got)
	}
}
