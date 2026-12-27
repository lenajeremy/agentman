package daemon

import (
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
	"github.com/lenajeremy/agentman/internal/tmux"
)

type handoffLaunch struct {
	cwd, prompt string
	images      []string
}

type handoffTestSource struct {
	kind     protocol.Kind
	sessions []protocol.Session
	messages map[string][]protocol.Message
	launched []handoffLaunch
	nextID   string
}

func (s *handoffTestSource) Kind() protocol.Kind { return s.kind }
func (s *handoffTestSource) Discover(context.Context) ([]protocol.Session, error) {
	return s.sessions, nil
}
func (s *handoffTestSource) Page(_ context.Context, id, _ string, _ int) (protocol.Page, error) {
	return protocol.NewPage(id, s.messages[id], "", false), nil
}
func (s *handoffTestSource) Follow(ctx context.Context, _ string, _ chan<- []protocol.Message) error {
	<-ctx.Done()
	return ctx.Err()
}
func (s *handoffTestSource) Launch(_ context.Context, cwd, prompt string, images []string) (string, error) {
	s.launched = append(s.launched, handoffLaunch{cwd: cwd, prompt: prompt, images: images})
	return s.nextID, nil
}

func TestSanitizeHandoffTextStripsControlAndBidi(t *testing.T) {
	raw := "Hello\x1b[31m world\u202Eevil\u2066\r\nNext\tline\x00"
	clean := sanitizeHandoffText(raw)
	if containsTerminalControl(clean) {
		t.Fatalf("sanitized text still contains control chars: %q", clean)
	}
	if !strings.Contains(clean, "Hello[31m worldevil\nNext\tline") {
		t.Fatalf("unexpected sanitized output: %q", clean)
	}
}

func TestRelatedSessionsSideForkAndSwitchAgent(t *testing.T) {
	dir := t.TempDir()
	claudeSrc := &handoffTestSource{
		kind: protocol.KindClaude,
		sessions: []protocol.Session{{
			ID:   "claude:parent-1",
			Kind: protocol.KindClaude,
			Name: "Auth refactor",
			Cwd:  dir,
		}},
		messages: map[string][]protocol.Message{
			"claude:parent-1": {
				{ID: "m1", Role: protocol.RoleUser, Text: "Refactor OAuth token refresh"},
				{ID: "m2", Role: protocol.RoleAssistant, Text: "I updated token.go to handle 401 retries."},
				{ID: "m3", Role: protocol.RoleAssistant, Tool: &protocol.Tool{Name: "Edit", Summary: "token.go", Status: protocol.ToolOK}},
				{ID: "m4", Role: protocol.RoleAssistant, IsSidechain: true, Text: "subagent noise"},
				{ID: "m5", Role: protocol.RoleUser, Text: "Also check PKCE flow\u202E"},
			},
		},
	}
	cursorSrc := &handoffTestSource{
		kind:   protocol.KindCursorCLI,
		nextID: "cursor-cli:acp:child-1",
	}

	reg := source.NewRegistry()
	reg.Add(claudeSrc)
	reg.Add(cursorSrc)
	sink := &recordingSink{}
	d := New(reg, sink)
	d.SetNamesFile(filepath.Join(t.TempDir(), "names.json"))
	d.SetLinksFile(filepath.Join(t.TempDir(), "links.json"))
	d.refresh(context.Background(), true)

	// 1. Cross-provider handoff: Claude -> Cursor CLI
	handoffReply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqSwitchAgent,
		SessionID: "claude:parent-1",
		Kind:      protocol.KindCursorCLI,
		Text:      "Finish adding unit tests for PKCE",
		ClientID:  "handoff-1",
	})
	if handoffReply.Type != protocol.EvtSessionStarted || handoffReply.SessionID != "cursor-cli:acp:child-1" {
		t.Fatalf("handoff reply = %+v", handoffReply)
	}
	if len(cursorSrc.launched) != 1 || cursorSrc.launched[0].cwd != dir {
		t.Fatalf("cursor launch = %+v", cursorSrc.launched)
	}
	prompt := cursorSrc.launched[0].prompt
	if containsTerminalControl(prompt) {
		t.Fatalf("handoff prompt contains control chars")
	}
	for _, want := range []string{`<agentman-handoff from="claude" to="cursor-cli" mode="full">`, "handed off from Claude Code", "Refactor OAuth token refresh", "token.go", "Finish adding unit tests for PKCE"} {
		if !strings.Contains(prompt, want) {
			t.Fatalf("handoff prompt missing %q:\n%s", want, prompt)
		}
	}
	if strings.Contains(prompt, "subagent noise") {
		t.Fatalf("handoff prompt leaked sidechain message")
	}
	linked := d.links.apply(protocol.Session{ID: "cursor-cli:acp:child-1", Kind: protocol.KindCursorCLI})
	if linked.ParentSessionID != "claude:parent-1" || linked.Relation != protocol.RelationHandoff {
		t.Fatalf("handoff link = %+v", linked)
	}

	// Idempotent retry on same ClientID must not launch again.
	retry := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqSwitchAgent,
		SessionID: "claude:parent-1",
		Kind:      protocol.KindCursorCLI,
		Text:      "Finish adding unit tests for PKCE",
		ClientID:  "handoff-1",
	})
	if retry.SessionID != "cursor-cli:acp:child-1" || len(cursorSrc.launched) != 1 {
		t.Fatalf("handoff retry was not idempotent: %+v, calls=%d", retry, len(cursorSrc.launched))
	}

	// 2. Side chat (/btw) targeted at cursor-cli
	cursorSrc.nextID = "cursor-cli:acp:side-1"
	sideReply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqStartSideChat,
		SessionID: "claude:parent-1",
		Kind:      protocol.KindCursorCLI,
		Text:      "Does PKCE need S256?",
		ClientID:  "side-1",
	})
	if sideReply.Type != protocol.EvtSessionStarted || sideReply.SessionID != "cursor-cli:acp:side-1" {
		t.Fatalf("side reply = %+v", sideReply)
	}
	sidePrompt := cursorSrc.launched[1].prompt
	if !strings.Contains(sidePrompt, `<agentman-handoff from="claude" to="cursor-cli" mode="side">`) ||
		!strings.Contains(sidePrompt, "isolated side chat (/btw)") ||
		!strings.HasSuffix(sidePrompt, "</agentman-handoff>\n\nDoes PKCE need S256?") {
		t.Fatalf("side prompt unexpected:\n%s", sidePrompt)
	}
	sideLink := d.links.apply(protocol.Session{ID: "cursor-cli:acp:side-1", Kind: protocol.KindCursorCLI})
	// Another agent has the thread by now, so its side chats are with that one.
	if sideLink.ParentSessionID != "cursor-cli:acp:child-1" || sideLink.Relation != protocol.RelationSide {
		t.Fatalf("side link = %+v", sideLink)
	}

	// 3. Fork session
	cursorSrc.nextID = "cursor-cli:acp:fork-1"
	forkReply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqForkSession,
		SessionID: "claude:parent-1",
		Kind:      protocol.KindCursorCLI,
		ClientID:  "fork-1",
	})
	if forkReply.Type != protocol.EvtSessionStarted || forkReply.SessionID != "cursor-cli:acp:fork-1" {
		t.Fatalf("fork reply = %+v", forkReply)
	}
	forkPrompt := cursorSrc.launched[2].prompt
	if !strings.Contains(forkPrompt, `<agentman-handoff from="claude" to="cursor-cli" mode="fork">`) ||
		!strings.Contains(forkPrompt, "</agentman-handoff>\n\n") {
		t.Fatalf("fork prompt unexpected:\n%s", forkPrompt)
	}
	forkLink := d.links.apply(protocol.Session{ID: "cursor-cli:acp:fork-1", Kind: protocol.KindCursorCLI})
	if forkLink.ParentSessionID != "claude:parent-1" || forkLink.Relation != protocol.RelationFork {
		t.Fatalf("fork link = %+v", forkLink)
	}

	// 4. SwitchAgent rejects missing target Kind
	bad := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqSwitchAgent,
		SessionID: "claude:parent-1",
		ClientID:  "bad-1",
	})
	if bad.Type != protocol.EvtError {
		t.Fatalf("expected error without target Kind, got %+v", bad)
	}

	// 5. Historical (ended) parent session remembered via folder listing still supports side chat.
	d.folders.remember([]protocol.Session{{ID: "claude:ended-parent", Kind: protocol.KindClaude, Name: "Archived work", Cwd: dir}})
	cursorSrc.nextID = "cursor-cli:acp:side-ended"
	endedSide := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqStartSideChat,
		SessionID: "claude:ended-parent",
		Kind:      protocol.KindCursorCLI,
		Text:      "What did we decide?",
		ClientID:  "side-ended-1",
	})
	if endedSide.Type != protocol.EvtSessionStarted || endedSide.SessionID != "cursor-cli:acp:side-ended" {
		t.Fatalf("ended parent side chat = %+v", endedSide)
	}

	// 6. Missing parent folder on disk returns a clear error instead of launching.
	goneDir := filepath.Join(t.TempDir(), "removed")
	d.folders.remember([]protocol.Session{{ID: "claude:gone-dir", Kind: protocol.KindClaude, Name: "Deleted", Cwd: goneDir}})
	goneReply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqForkSession,
		SessionID: "claude:gone-dir",
		Kind:      protocol.KindCursorCLI,
		ClientID:  "fork-gone-1",
	})
	if goneReply.Type != protocol.EvtError || !strings.Contains(goneReply.Error, "no longer on disk") {
		t.Fatalf("expected missing folder error, got %+v", goneReply)
	}

	// 7. Concurrent sweep race patch: if d.sessions already contains child ID when links.set runs,
	// startRelatedSession patches ParentSessionID/Relation/Name and emits EvtSessionUpdate.
	cursorSrc.nextID = "cursor-cli:acp:raced-side"
	d.mu.Lock()
	d.sessions["cursor-cli:acp:raced-side"] = protocol.Session{ID: "cursor-cli:acp:raced-side", Kind: protocol.KindCursorCLI, Name: "raw"}
	d.mu.Unlock()
	racedReply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqStartSideChat,
		SessionID: "claude:parent-1",
		Kind:      protocol.KindCursorCLI,
		Text:      "Check race patch",
		ClientID:  "side-raced-1",
	})
	if racedReply.Type != protocol.EvtSessionStarted {
		t.Fatalf("raced side chat = %+v", racedReply)
	}
	d.mu.Lock()
	patched := d.sessions["cursor-cli:acp:raced-side"]
	d.mu.Unlock()
	if patched.ParentSessionID != "cursor-cli:acp:child-1" || patched.Relation != protocol.RelationSide || patched.Name != "Check race patch" {
		t.Fatalf("expected patched live session, got %+v", patched)
	}

	// Ensure dir still exists (sanity)
	if _, err := os.Stat(dir); err != nil {
		t.Fatal(err)
	}
}

func TestInPlaceHandoffStitchesTimelineAndDeltaSwitchBack(t *testing.T) {
	dir := t.TempDir()
	claudeSrc := &mentionTestSource{
		kind: protocol.KindClaude,
		sessions: []protocol.Session{{
			ID:        "claude:main-1",
			Kind:      protocol.KindClaude,
			Name:      "Billing refactor",
			Cwd:       dir,
			State:     protocol.StateIdle,
			Inject:    protocol.InjectTmux,
			Model:     "claude-opus-4-6",
			StartedAt: 1000,
		}},
		messages: map[string][]protocol.Message{
			"claude:main-1": {
				{ID: "cl-1", SessionID: "claude:main-1", Role: protocol.RoleUser, Ts: 1010, Text: "Audit Stripe invoice retries"},
				{ID: "cl-2", SessionID: "claude:main-1", Role: protocol.RoleAssistant, Ts: 1020, Text: "Found missing idempotency key in webhooks.go."},
			},
		},
	}
	cursorSrc := &mentionTestSource{
		kind:     protocol.KindCursorCLI,
		nextID:   "cursor-cli:seg-2",
		messages: map[string][]protocol.Message{},
	}

	linksPath := filepath.Join(t.TempDir(), "links.json")
	reg := source.NewRegistry()
	reg.Add(claudeSrc)
	reg.Add(cursorSrc)
	sink := &recordingSink{}
	d := New(reg, sink)
	d.SetNamesFile(filepath.Join(t.TempDir(), "names.json"))
	d.SetLinksFile(linksPath)
	d.refresh(context.Background(), true)

	// 1. Switch Claude -> Cursor in place.
	sw1 := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqSwitchAgent,
		SessionID: "claude:main-1",
		Kind:      protocol.KindCursorCLI,
		Text:      "Write a regression test for invoice retries",
		ClientID:  "sw-1",
	})
	if sw1.Type != protocol.EvtSessionStarted || sw1.SessionID != "cursor-cli:seg-2" {
		t.Fatalf("switch 1 = %+v", sw1)
	}
	if len(cursorSrc.launched) != 1 {
		t.Fatalf("expected 1 cursor launch, got %d", len(cursorSrc.launched))
	}
	if !strings.Contains(cursorSrc.launched[0].prompt, `mode="full"`) ||
		!strings.Contains(cursorSrc.launched[0].prompt, "Audit Stripe invoice retries") ||
		!strings.Contains(cursorSrc.launched[0].prompt, "Write a regression test for invoice retries") {
		t.Fatalf("unexpected full handoff prompt:\n%s", cursorSrc.launched[0].prompt)
	}

	// Simulate Cursor session now live and having produced 2 turns (including skewed earlier Ts!).
	cursorSrc.sessions = []protocol.Session{{
		ID:        "cursor-cli:seg-2",
		Kind:      protocol.KindCursorCLI,
		Name:      "Billing refactor",
		Cwd:       dir,
		State:     protocol.StateIdle,
		Inject:    protocol.InjectAPI,
		StartedAt: 2000,
	}}
	cursorSrc.messages["cursor-cli:seg-2"] = []protocol.Message{
		{ID: "cu-1", SessionID: "cursor-cli:seg-2", Role: protocol.RoleUser, Ts: 900, Text: cursorSrc.launched[0].prompt},
		{ID: "cu-2", SessionID: "cursor-cli:seg-2", Role: protocol.RoleAssistant, Ts: 950, Text: "Added TestInvoiceRetryIdempotency in webhooks_test.go."},
	}
	d.refresh(context.Background(), false)

	// Claude must now be marked SupersededBy cursor-cli:seg-2, while cursor-cli:seg-2 is active.
	snap := d.snapshot()
	byID := map[string]protocol.Session{}
	for _, s := range snap {
		byID[s.ID] = s
	}
	if byID["claude:main-1"].SupersededBy != "cursor-cli:seg-2" {
		t.Fatalf("expected claude:main-1 SupersededBy=cursor-cli:seg-2, got %+v", byID["claude:main-1"])
	}
	if byID["cursor-cli:seg-2"].SupersededBy != "" {
		t.Fatalf("expected active cursor-cli:seg-2 SupersededBy empty, got %+v", byID["cursor-cli:seg-2"])
	}

	// FetchMessages on cursor-cli:seg-2 stitches Claude -> Divider -> Cursor with monotonic Ts!
	page1Ev := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqFetchMessages,
		SessionID: "cursor-cli:seg-2",
		Limit:     40,
	})
	if page1Ev.Type != protocol.EvtPage || page1Ev.Page == nil {
		t.Fatalf("stitched page1 = %+v", page1Ev)
	}
	msgs := page1Ev.Page.Messages
	if len(msgs) != 5 {
		t.Fatalf("expected 5 stitched messages (2 claude + 1 divider + 2 cursor), got %d: %+v", len(msgs), msgs)
	}
	if msgs[2].Role != protocol.RoleSystem || msgs[2].Notice != protocol.NoticeHandoff ||
		msgs[2].Handoff == nil || msgs[2].Handoff.FromKind != protocol.KindClaude || msgs[2].Handoff.ToKind != protocol.KindCursorCLI {
		t.Fatalf("unexpected divider message: %+v", msgs[2])
	}
	// Verify strict monotonic timestamps despite Cursor's skewed Ts (900, 950),
	// while keeping the active segment's native IDs and timestamps untouched.
	for i := 1; i < len(msgs); i++ {
		if msgs[i].Ts <= msgs[i-1].Ts {
			t.Fatalf("timestamps not strictly monotonic at %d: %d <= %d", i, msgs[i].Ts, msgs[i-1].Ts)
		}
	}
	if msgs[3].ID != "cu-1" || msgs[3].Ts != 900 || msgs[4].ID != "cu-2" || msgs[4].Ts != 950 {
		t.Fatalf("active segment IDs/Ts altered: %+v %+v", msgs[3], msgs[4])
	}

	// Verify cursor pagination across stitched segments (limit=2).
	pagedA := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqFetchMessages,
		SessionID: "cursor-cli:seg-2",
		Limit:     2,
	})
	if !pagedA.Page.HasMore || pagedA.Page.NextCursor == "" || len(pagedA.Page.Messages) != 2 {
		t.Fatalf("pagedA = %+v", pagedA.Page)
	}
	pagedB := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqFetchMessages,
		SessionID: "cursor-cli:seg-2",
		Before:    pagedA.Page.NextCursor,
		Limit:     2,
	})
	if !pagedB.Page.HasMore || len(pagedB.Page.Messages) != 2 || pagedB.Page.Messages[1].Notice != protocol.NoticeHandoff {
		t.Fatalf("pagedB = %+v", pagedB.Page)
	}

	// 2. Switch BACK Cursor -> Claude: must reuse live claude:main-1 with DELTA-only prompt!
	sw2 := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqSwitchAgent,
		SessionID: "cursor-cli:seg-2",
		Kind:      protocol.KindClaude,
		Text:      "Review the new test and run go test",
		ClientID:  "sw-2",
	})
	if sw2.Type != protocol.EvtSessionStarted || sw2.SessionID != "claude:main-1" {
		t.Fatalf("switch-back reply = %+v", sw2)
	}
	if len(claudeSrc.launched) != 0 {
		t.Fatalf("switch-back should reuse live claude:main-1 without launching, launched=%d", len(claudeSrc.launched))
	}
	if len(claudeSrc.injected) != 1 || claudeSrc.injected[0].id != "claude:main-1" {
		t.Fatalf("expected 1 delta injection into claude:main-1, got %+v", claudeSrc.injected)
	}
	deltaPrompt := claudeSrc.injected[0].text
	if !strings.Contains(deltaPrompt, `mode="delta"`) ||
		!strings.Contains(deltaPrompt, "TestInvoiceRetryIdempotency") ||
		!strings.Contains(deltaPrompt, "Review the new test and run go test") {
		t.Fatalf("unexpected delta prompt:\n%s", deltaPrompt)
	}
	if strings.Contains(deltaPrompt, "Audit Stripe invoice retries") {
		t.Fatalf("delta prompt repeated Claude's own earlier turns:\n%s", deltaPrompt)
	}

	// Simulate Claude appending the delta turn + reply.
	claudeSrc.messages["claude:main-1"] = append(claudeSrc.messages["claude:main-1"],
		protocol.Message{ID: "cl-3", SessionID: "claude:main-1", Role: protocol.RoleUser, Ts: 3010, Text: deltaPrompt},
		protocol.Message{ID: "cl-4", SessionID: "claude:main-1", Role: protocol.RoleAssistant, Ts: 3020, Text: "Tests pass cleanly."},
	)
	d.refresh(context.Background(), false)

	// Now cursor-cli:seg-2 is superseded and claude:main-1 is active again!
	snap2 := d.snapshot()
	byID2 := map[string]protocol.Session{}
	for _, s := range snap2 {
		byID2[s.ID] = s
	}
	if byID2["cursor-cli:seg-2"].SupersededBy != "claude:main-1" || byID2["claude:main-1"].SupersededBy != "" {
		t.Fatalf("post switch-back superseded state wrong: claude=%+v cursor=%+v", byID2["claude:main-1"], byID2["cursor-cli:seg-2"])
	}

	// FetchMessages on claude:main-1 must stitch all 3 segments (2 + div + 2 + div + 2 = 8) with NO duplicates!
	page2Ev := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqFetchMessages,
		SessionID: "claude:main-1",
		Limit:     40,
	})
	msgs2 := page2Ev.Page.Messages
	if len(msgs2) != 8 {
		t.Fatalf("expected 8 stitched messages across 3 segments, got %d: %+v", len(msgs2), msgs2)
	}
	if msgs2[5].Notice != protocol.NoticeHandoff || msgs2[5].Handoff.Mode != "delta" {
		t.Fatalf("expected delta divider at index 5, got %+v", msgs2[5])
	}
	if msgs2[6].ID != "cl-3" || msgs2[7].ID != "cl-4" {
		t.Fatalf("active resumed segment tail mismatch: %+v %+v", msgs2[6], msgs2[7])
	}

	// 3. Reload links.json from disk and verify handoff segments persist across daemon restart.
	reloaded := loadSessionLinks(linksPath)
	thread := reloaded.handoffThreadFor("claude:main-1")
	if thread == nil || len(thread.Segments) != 3 || thread.ActiveSessionID != "claude:main-1" {
		t.Fatalf("reloaded handoff thread = %+v", thread)
	}
}

func TestLinksLegacyFileFormatStillLoads(t *testing.T) {
	path := filepath.Join(t.TempDir(), "links.json")
	legacyJSON := `{"claude:child":{"parentId":"claude:parent","relation":"fork","updatedAt":12345}}`
	if err := os.WriteFile(path, []byte(legacyJSON), 0o600); err != nil {
		t.Fatal(err)
	}
	loaded := loadSessionLinks(path)
	s := loaded.apply(protocol.Session{ID: "claude:child", Kind: protocol.KindClaude})
	if s.ParentSessionID != "claude:parent" || s.Relation != protocol.RelationFork {
		t.Fatalf("legacy link not loaded: %+v", s)
	}
}

func TestClampLiveHandoffMessagesAndSessionNormalization(t *testing.T) {
	dir := t.TempDir()
	claudeSrc := &handoffTestSource{
		kind: protocol.KindClaude,
		sessions: []protocol.Session{{
			ID:     "claude:c1",
			Kind:   protocol.KindClaude,
			Name:   "Auth",
			Cwd:    dir,
			State:  protocol.StateIdle,
			Inject: protocol.InjectTmux,
		}},
		messages: map[string][]protocol.Message{
			"claude:c1": {
				{ID: "m1", SessionID: "claude:c1", Role: protocol.RoleUser, Ts: 50_000, Text: "Hello"},
				{ID: "m2", SessionID: "claude:c1", Role: protocol.RoleAssistant, Ts: 50_900, Text: "Done"},
			},
		},
	}
	agSrc := &handoffTestSource{
		kind:   protocol.KindCursorCLI,
		nextID: "cursor-cli:ag-1",
	}

	reg := source.NewRegistry()
	reg.Add(claudeSrc)
	reg.Add(agSrc)
	sink := &recordingSink{}
	d := New(reg, sink)
	d.SetLinksFile(filepath.Join(t.TempDir(), "links.json"))
	d.refresh(context.Background(), true)

	reply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqSwitchAgent,
		SessionID: "claude:c1",
		Kind:      protocol.KindCursorCLI,
		Text:      "hey dude",
		ClientID:  "clamp-1",
	})
	if reply.Type != protocol.EvtSessionStarted {
		t.Fatalf("switch reply = %+v", reply)
	}

	// Prefetch before target writes any messages: divider sits right after claude's last msg (50_901).
	pageEv := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqFetchMessages,
		SessionID: "cursor-cli:ag-1",
		Limit:     40,
	})
	if len(pageEv.Page.Messages) != 3 || pageEv.Page.Messages[2].Notice != protocol.NoticeHandoff {
		t.Fatalf("unexpected initial stitched page: %+v", pageEv.Page.Messages)
	}
	divTs := pageEv.Page.Messages[2].Ts
	if divTs != 50_901 {
		t.Fatalf("divTs = %d, want 50901", divTs)
	}

	// Live message arrives with whole-second truncated timestamp (50_000 < 50_901):
	// clampLiveHandoffMessages must keep it strictly after the divider!
	batch := []protocol.Message{
		{ID: "s000000", SessionID: "cursor-cli:ag-1", Role: protocol.RoleUser, Ts: 50_000, Text: "hey dude"},
		{ID: "s000001", SessionID: "cursor-cli:ag-1", Role: protocol.RoleAssistant, Ts: 50_000, Text: "Hey!"},
	}
	d.clampLiveHandoffMessages("cursor-cli:ag-1", batch)
	if batch[0].Ts <= divTs || batch[1].Ts <= batch[0].Ts {
		t.Fatalf("live batch was not clamped strictly after divider %d: %+v", divTs, batch)
	}

	// normalizeDiscoveredSessions must strip raw <agentman-handoff> and <referenced_context>
	// wrappers from both Name and Queued (including pane-truncated tags).
	norm := normalizeDiscoveredSessions([]protocol.Session{{
		ID:       "antigravity:a1",
		NativeID: "a1",
		Kind:     protocol.KindAntigravity,
		Name:     `<agentman-handoff from="claude" to="antigravity" mode="full">You (Antigravity)…`,
		Cwd:      "/tmp/demo-app",
		Queued: []string{
			`<agentman-handoff from="claude" to="antigravity" mode="delta">` + "\nContext\n</agentman-handoff>\n\nhey dude",
			`<agentman-handoff from="claude" to="antigravity" mode="delta">truncated`,
			"check PR #42\n\n<referenced_context>\nAttached context from Agentman mentions:\n<pull_request number=\"42\" title=\"Fix\" state=\"OPEN\">\nbody\n</pull_request>\n</referenced_context>",
		},
	}})
	if len(norm) != 1 {
		t.Fatalf("norm = %+v", norm)
	}
	if norm[0].Name != "demo-app" {
		t.Fatalf("normalized name = %q, want %q", norm[0].Name, "demo-app")
	}
	wantQueued := []string{"hey dude", "Handing off context…", "check PR #42"}
	if len(norm[0].Queued) != len(wantQueued) {
		t.Fatalf("normalized queued = %#v, want %#v", norm[0].Queued, wantQueued)
	}
	for i := range wantQueued {
		if norm[0].Queued[i] != wantQueued[i] {
			t.Fatalf("queued[%d] = %q, want %q", i, norm[0].Queued[i], wantQueued[i])
		}
	}
}

// A phone's switch to another agent brings the pictures it sent with the
// message, collected from the relay as a phone's message's are; one that
// can't be collected stops the switch rather than going without it.
func TestSwitchAgentBringsPhoneUploads(t *testing.T) {
	dir := t.TempDir()
	claudeSrc := &handoffTestSource{
		kind: protocol.KindClaude,
		sessions: []protocol.Session{{
			ID: "claude:parent-1", Kind: protocol.KindClaude, Name: "Checkout", Cwd: dir,
		}},
		messages: map[string][]protocol.Message{
			"claude:parent-1": {{ID: "m1", Role: protocol.RoleUser, Text: "Fix the checkout layout"}},
		},
	}
	// Cursor launches through its source, which this test stands in for;
	// another kind would start a real agent in tmux.
	cursorSrc := &handoffTestSource{kind: protocol.KindCursorCLI, nextID: "cursor-cli:acp:child-1"}
	reg := source.NewRegistry()
	reg.Add(claudeSrc)
	reg.Add(cursorSrc)
	d := New(reg, &recordingSink{})
	d.SetNamesFile(filepath.Join(t.TempDir(), "names.json"))
	d.SetLinksFile(filepath.Join(t.TempDir(), "links.json"))
	d.refresh(context.Background(), true)

	d.SetAttachments(&fakeStore{err: errors.New("that image expired before it could be collected")})
	failed := d.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqSwitchAgent, SessionID: "claude:parent-1", Kind: protocol.KindCursorCLI,
		Text: "Like this one", UploadIDs: []string{"TICKET1"}, ClientID: "switch-0",
	})
	if failed.Type != protocol.EvtError || !strings.Contains(failed.Error, "expired") || len(cursorSrc.launched) != 0 {
		t.Fatalf("a lost picture should stop the switch: %+v, launched %d", failed, len(cursorSrc.launched))
	}

	d.SetAttachments(&fakeStore{paths: map[string]string{"TICKET1": "/Users/mac/.agentman/images/claude-parent-1/shot.png"}})
	reply := d.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqSwitchAgent, SessionID: "claude:parent-1", Kind: protocol.KindCursorCLI,
		Text: "Like this one", UploadIDs: []string{"TICKET1"}, ClientID: "switch-1",
	})
	if reply.Type != protocol.EvtSessionStarted || reply.SessionID != "cursor-cli:acp:child-1" {
		t.Fatalf("switch reply = %+v", reply)
	}
	if reply.Uploads != 1 {
		t.Fatalf("the phone is told its picture went too: %d", reply.Uploads)
	}
	if len(cursorSrc.launched) != 1 || !strings.Contains(cursorSrc.launched[0].prompt, "/Users/mac/.agentman/images/claude-parent-1/shot.png") ||
		len(cursorSrc.launched[0].images) != 1 {
		t.Fatalf("the picture and its path should reach Cursor: %+v", cursorSrc.launched)
	}

	tooMany := validateRequest(protocol.Request{
		Type: protocol.ReqSwitchAgent, SessionID: "claude:parent-1", Kind: protocol.KindCursorCLI, ClientID: "c",
		UploadIDs: []string{"A", "B", "C", "D", "E"},
	})
	if tooMany == nil {
		t.Fatal("more pictures than a message takes should be refused")
	}
}

// A phone's question in a side chat brings its pictures too.
func TestSideChatBringsPhoneUploads(t *testing.T) {
	dir := t.TempDir()
	cursorSrc := &handoffTestSource{
		kind: protocol.KindCursorCLI,
		sessions: []protocol.Session{{
			ID: "cursor-cli:acp:parent-1", Kind: protocol.KindCursorCLI, Name: "Checkout", Cwd: dir,
		}},
		messages: map[string][]protocol.Message{
			"cursor-cli:acp:parent-1": {{ID: "m1", Role: protocol.RoleUser, Text: "Fix the checkout layout"}},
		},
		nextID: "cursor-cli:acp:side-1",
	}
	reg := source.NewRegistry()
	reg.Add(cursorSrc)
	d := New(reg, &recordingSink{})
	d.SetNamesFile(filepath.Join(t.TempDir(), "names.json"))
	d.SetLinksFile(filepath.Join(t.TempDir(), "links.json"))
	d.refresh(context.Background(), true)
	d.SetAttachments(&fakeStore{paths: map[string]string{"TICKET1": "/Users/mac/.agentman/images/side/shot.png"}})

	reply := d.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqStartSideChat, SessionID: "cursor-cli:acp:parent-1",
		Text: "Why is this button grey?", UploadIDs: []string{"TICKET1"}, ClientID: "side-1",
	})
	if reply.Type != protocol.EvtSessionStarted || reply.SessionID != "cursor-cli:acp:side-1" {
		t.Fatalf("side chat reply = %+v", reply)
	}
	if len(cursorSrc.launched) != 1 || !strings.Contains(cursorSrc.launched[0].prompt, "/Users/mac/.agentman/images/side/shot.png") ||
		len(cursorSrc.launched[0].images) != 1 {
		t.Fatalf("the picture and its path should reach the side chat: %+v", cursorSrc.launched)
	}
}

// What a side chat's question names with # goes with it, as in any message.
func TestSideChatBringsWhatItsQuestionNames(t *testing.T) {
	dir := t.TempDir()
	src := &handoffTestSource{
		kind: protocol.KindCursorCLI,
		sessions: []protocol.Session{
			{ID: "cursor-cli:acp:parent-1", Kind: protocol.KindCursorCLI, Name: "Checkout", Cwd: dir},
			{ID: "cursor-cli:acp:prior", Kind: protocol.KindCursorCLI, Name: "Prior Thread", Cwd: dir},
		},
		messages: map[string][]protocol.Message{
			"cursor-cli:acp:prior": {{ID: "p1", Role: protocol.RoleAssistant, Text: "Root cause was the missing clock."}},
		},
		nextID: "cursor-cli:acp:side-1",
	}
	reg := source.NewRegistry()
	reg.Add(src)
	d := New(reg, &recordingSink{})
	d.SetNamesFile(filepath.Join(t.TempDir(), "names.json"))
	d.SetLinksFile(filepath.Join(t.TempDir(), "links.json"))
	d.refresh(context.Background(), true)
	reply := d.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqStartSideChat, SessionID: "cursor-cli:acp:parent-1", ClientID: "side-1",
		Text:       `Does Thread "Prior Thread" explain it?`,
		References: []protocol.MentionRef{{Kind: protocol.MentionThread, ID: "cursor-cli:acp:prior", Name: "Prior Thread"}},
	})
	if reply.Type != protocol.EvtSessionStarted || len(src.launched) != 1 {
		t.Fatalf("side chat reply = %+v", reply)
	}
	if !strings.Contains(src.launched[0].prompt, "Root cause was the missing clock.") {
		t.Fatalf("the thread it names should go with it:\n%s", src.launched[0].prompt)
	}
}

// A long thread fills the whole carried-over budget, which is more than tmux
// takes in one command: switching it to Claude Code failed with "could not
// start session: command too long".
func TestALongThreadMovesToAnAgentStartedInTmux(t *testing.T) {
	if !tmux.Available() {
		t.Skip("tmux not installed")
	}
	bin, dir := t.TempDir(), t.TempDir()
	started := filepath.Join(bin, "started")
	fake := "#!/bin/sh\nfor last in \"$@\"; do :; done\nprintf '%s' \"$last\" > '" + started + ".tmp'\nmv '" + started + ".tmp' '" + started + "'\nsleep 30\n"
	if err := os.WriteFile(filepath.Join(bin, "claude"), []byte(fake), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))

	var messages []protocol.Message
	for i := range 60 {
		role := protocol.RoleUser
		if i%2 == 1 {
			role = protocol.RoleAssistant
		}
		messages = append(messages, protocol.Message{
			ID: fmt.Sprintf("m%d", i), Role: role, Text: fmt.Sprintf("Turn %d. ", i) + strings.Repeat("It's a \"long\" answer with $HOME in it. ", 40),
		})
	}
	reg := source.NewRegistry()
	reg.Add(&handoffTestSource{
		kind:     protocol.KindAntigravity,
		sessions: []protocol.Session{{ID: "antigravity:long-1", Kind: protocol.KindAntigravity, Name: "Kraken", Cwd: dir}},
		messages: map[string][]protocol.Message{"antigravity:long-1": messages},
	})
	d := New(reg, &recordingSink{})
	d.SetNamesFile(filepath.Join(t.TempDir(), "names.json"))
	d.SetLinksFile(filepath.Join(t.TempDir(), "links.json"))
	d.refresh(context.Background(), true)

	for _, request := range []protocol.Request{
		{Type: protocol.ReqSwitchAgent, ClientID: "long-switch"},
		{Type: protocol.ReqForkSession, ClientID: "long-fork"},
	} {
		_ = os.Remove(started)
		request.SessionID, request.Kind, request.Text = "antigravity:long-1", protocol.KindClaude, "hello"
		reply := d.Handle(context.Background(), request)
		if reply.Type != protocol.EvtSessionStarted || !strings.HasPrefix(reply.SessionID, "claude:") {
			t.Fatalf("%s: %+v", request.Type, reply)
		}
		name := tmux.Prefix + "claude-" + strings.TrimPrefix(reply.SessionID, "claude:")
		t.Cleanup(func() { _ = tmux.Kill(context.Background(), name) })

		var prompt []byte
		for range 60 {
			if prompt, _ = os.ReadFile(started); len(prompt) > 0 {
				break
			}
			time.Sleep(50 * time.Millisecond)
		}
		got := string(prompt)
		if len(got) < handoffBudgetBytes-1024 {
			t.Errorf("%s: the thread should fill the budget to test this: %d bytes", request.Type, len(got))
		}
		if !strings.HasPrefix(got, "<agentman-handoff") || !strings.Contains(got, "Turn 59. It's a \"long\" answer with $HOME in it.") ||
			!strings.HasSuffix(got, "</agentman-handoff>\n\nhello") {
			t.Errorf("%s: Claude got %d bytes, not the whole context and message", request.Type, len(got))
		}
	}
}
