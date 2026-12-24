package manager

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

type stuckRig struct {
	h        *harness
	now      time.Time
	messages []protocol.Message
	session  protocol.Session
}

func newStuckRig(t *testing.T, trust string) *stuckRig {
	t.Helper()
	h := newHarness(t, &scriptedModel{}, true)
	r := &stuckRig{h: h, now: time.UnixMilli(10_000_000)}
	r.session = protocol.Session{ID: "a", Kind: protocol.KindClaude, Name: "Throttle", Cwd: "/w/api", State: protocol.StateBusy,
		Inject: protocol.InjectTmux, LastActivityAt: r.now.UnixMilli()}
	h.m.now = func() time.Time { return r.now }
	h.agents.answer = func(req protocol.Request) protocol.Event {
		switch req.Type {
		case protocol.ReqFetchMessages:
			return protocol.Event{Page: &protocol.Page{Messages: r.messages}}
		case protocol.ReqStartSession:
			return protocol.Event{SessionID: "new"}
		}
		return protocol.Event{Status: protocol.StatusDelivered}
	}
	h.m.mu.Lock()
	h.m.settings.Autopilot = &protocol.Autopilot{Unstick: true}
	h.m.settings.Trust = []protocol.FolderTrust{{Folder: "/w", Level: trust}}
	h.m.mu.Unlock()
	return r
}

func (r *stuckRig) sweep() {
	r.h.agents.setSessions([]protocol.Session{r.session})
	r.h.m.checkStuck(context.Background())
}

func failedSteps(n int) []protocol.Message {
	messages := []protocol.Message{{ID: "u", Role: protocol.RoleUser, Text: "Go"}}
	for i := 0; i < n; i++ {
		messages = append(messages, protocol.Message{ID: "t" + string(rune('a'+i)), Role: protocol.RoleTool,
			Tool: &protocol.Tool{Name: "Bash", Summary: "go test", Status: protocol.ToolError}})
	}
	return messages
}

func cards(h *harness) []protocol.ManagerEntry { return h.m.conversation.openCards() }

func TestNothingIsWatchedUntilTurnedOn(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.h.m.mu.Lock()
	r.h.m.settings.Autopilot = nil
	r.h.m.mu.Unlock()
	r.messages = failedSteps(6)
	r.sweep()
	if len(cards(r.h)) != 0 || len(r.h.agents.sent(protocol.ReqFetchMessages)) != 0 {
		t.Fatal("watched while off")
	}
}

func TestRepeatedFailureIsOfferedOnSuggestAndOnlyOnce(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.messages = failedSteps(failingRun)
	r.sweep()
	r.sweep()
	got := cards(r.h)
	if len(got) != 1 || got[0].Card.Offer["reason"] != stuckFailing || !strings.Contains(got[0].Card.Title, "failed 4 times") {
		t.Fatalf("%+v", got)
	}
	if len(r.h.agents.sent(protocol.ReqSendMessage)) != 0 {
		t.Fatal("told it without being trusted to")
	}
}

func TestOnHandleARepeatedFailureGetsOneNudge(t *testing.T) {
	r := newStuckRig(t, protocol.TrustHandle)
	r.messages = failedSteps(failingRun)
	r.sweep()
	r.sweep()
	sent := r.h.agents.sent(protocol.ReqSendMessage)
	if len(sent) != 1 || sent[0].Text != nudgeText || len(cards(r.h)) != 0 {
		t.Fatalf("sent %+v, cards %+v", sent, cards(r.h))
	}
}

func TestAWatchedFolderIsOnlyTold(t *testing.T) {
	r := newStuckRig(t, protocol.TrustWatch)
	r.messages = failedSteps(failingRun)
	r.sweep()
	if len(r.h.agents.sent(protocol.ReqSendMessage)) != 0 || len(cards(r.h)) != 1 {
		t.Fatal("acted in a watched folder")
	}
}

// Agents were told "it keeps failing" for reading a long file in pieces.
func TestWorkingThroughOneFileIsNotStuck(t *testing.T) {
	for _, tool := range []string{"Read", "edit_file"} {
		r := newStuckRig(t, protocol.TrustHandle)
		for i := 0; i < 12; i++ {
			r.messages = append(r.messages, protocol.Message{ID: string(rune('a' + i)), Role: protocol.RoleTool, Tool: &protocol.Tool{Name: tool, Summary: "src/checker.rs", Status: protocol.ToolOK}})
			r.sweep()
		}
		if len(cards(r.h)) != 0 || len(r.h.agents.sent(protocol.ReqSendMessage)) != 0 {
			t.Fatalf("%s: told a working agent it was failing", tool)
		}
	}
}

func TestStepsStartedTogetherAreOneTry(t *testing.T) {
	r := newStuckRig(t, protocol.TrustHandle)
	r.messages = failedSteps(8)
	for i := range r.messages {
		r.messages[i].Ts = 1_000_000 + int64(i/4)*60_000
	}
	r.sweep()
	if len(cards(r.h)) != 0 || len(r.h.agents.sent(protocol.ReqSendMessage)) != 0 {
		t.Fatal("two tries of four steps each counted as eight")
	}
	for i := range r.messages {
		r.messages[i].Ts = 1_000_000 + int64(i)*5_000
	}
	r.sweep()
	if len(r.h.agents.sent(protocol.ReqSendMessage)) != 1 {
		t.Fatal("eight tries, five seconds apart, went unnoticed")
	}
}

func TestATryThatPartlyWorkedIsNotAFailure(t *testing.T) {
	// Steps started together finish in any order: which is last says nothing.
	for _, worked := range []int{1, 2, 3} {
		r := newStuckRig(t, protocol.TrustHandle)
		r.messages = failedSteps(6)
		for i := range r.messages {
			// Steps 1 to 3 are one try; 4, 5 and 6 one each.
			r.messages[i].Ts = 1_000_000 + int64(max(i, 3))*60_000
		}
		r.messages[worked].Tool.Status = protocol.ToolOK
		r.sweep()
		if len(cards(r.h)) != 0 || len(r.h.agents.sent(protocol.ReqSendMessage)) != 0 {
			t.Fatalf("three failed tries and one that partly worked (step %d) counted as four", worked)
		}
	}
}

func TestStepsAPersonRefusedAreNotFailures(t *testing.T) {
	for _, said := range []string{
		"The user doesn't want to proceed with this tool use. The tool use was rejected (eg. if it was a file edit…",
		"user denied permission for mcp(agentman/search_notes)", "Interrupted", "[Request interrupted by user for tool use]",
		"exec command rejected by user",
	} {
		r := newStuckRig(t, protocol.TrustHandle)
		r.messages = failedSteps(6)
		for i := range r.messages[1:] {
			r.messages[i+1].Text = said
		}
		r.sweep()
		if len(cards(r.h)) != 0 || len(r.h.agents.sent(protocol.ReqSendMessage)) != 0 {
			t.Fatalf("counted as failing: %q", said)
		}
	}
	// A failure that only mentions one is still a failure.
	r := newStuckRig(t, protocol.TrustHandle)
	r.messages = failedSteps(6)
	for i := range r.messages[1:] {
		r.messages[i+1].Text = "Exit code 1\nFAIL: TestInterruptedUpload"
	}
	r.sweep()
	if len(r.h.agents.sent(protocol.ReqSendMessage)) != 1 {
		t.Fatal("a real failure was let go")
	}
}

func TestAnotherTryUnderWayDoesNotClearTheCard(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.messages = failedSteps(failingRun)
	r.sweep()
	r.messages = append(r.messages, protocol.Message{ID: "next", Role: protocol.RoleTool, Tool: &protocol.Tool{Name: "Bash", Summary: "go test", Status: protocol.ToolRunning}})
	r.sweep()
	if len(cards(r.h)) != 1 {
		t.Fatal("the card went while it was only trying again")
	}
}

// Antigravity holds a message until its turn ends, half an hour later once.
func TestAntigravityIsToldToReadItNow(t *testing.T) {
	r := newStuckRig(t, protocol.TrustHandle)
	r.session.Kind = protocol.KindAntigravity
	r.messages = failedSteps(failingRun)
	refusals := 2 // the pane takes a moment to show the message
	answer := r.h.agents.answer
	r.h.agents.answer = func(req protocol.Request) protocol.Event {
		if req.Type == protocol.ReqSendQueued && refusals > 0 {
			refusals--
			return protocol.Event{Status: protocol.StatusFailed, Error: "source: Antigravity isn't holding any messages now"}
		}
		return answer(req)
	}
	r.sweep()
	r.sweep()
	if sent, now := r.h.agents.sent(protocol.ReqSendMessage), r.h.agents.sent(protocol.ReqSendQueued); len(sent) != 1 || len(now) != 3 {
		t.Fatalf("sent %d, told to read now %d times", len(sent), len(now))
	}
}

func TestAMessageAntigravityStillHoldsIsNotCountedAsRead(t *testing.T) {
	for _, held := range []bool{true, false} {
		r := newStuckRig(t, protocol.TrustHandle)
		r.session.Kind = protocol.KindAntigravity
		r.messages = failedSteps(failingRun)
		answer := r.h.agents.answer
		r.h.agents.answer = func(req protocol.Request) protocol.Event {
			if req.Type != protocol.ReqSendQueued {
				return answer(req)
			}
			if held {
				now := r.session
				now.Queued = []string{nudgeText}
				r.h.agents.setSessions([]protocol.Session{now})
			}
			return protocol.Event{Status: protocol.StatusFailed, Error: "source: it can't"}
		}
		r.sweep()
		if got := len(cards(r.h)); (got == 1) != held {
			t.Fatalf("held %v: %d cards", held, got)
		}
	}
}

func TestKiroInItsTerminalReadsItMidTurn(t *testing.T) {
	r := newStuckRig(t, protocol.TrustHandle)
	r.session.Kind = protocol.KindKiro
	r.messages = failedSteps(failingRun)
	r.sweep()
	if len(r.h.agents.sent(protocol.ReqSendMessage)) != 1 || len(cards(r.h)) != 0 {
		t.Fatal("not told")
	}
}

func TestOneThatWouldReadItLateIsOnlyOffered(t *testing.T) {
	for name, change := range map[string]func(*protocol.Session){
		"holds messages until its turn ends": func(s *protocol.Session) { s.Kind, s.Inject = protocol.KindKiro, protocol.InjectAPI },
		"has no pane":                        func(s *protocol.Session) { s.Inject = protocol.InjectHook },
		"has the user's message waiting": func(s *protocol.Session) {
			s.Kind, s.Queued = protocol.KindAntigravity, []string{"Try the other file"}
		},
	} {
		r := newStuckRig(t, protocol.TrustHandle)
		change(&r.session)
		r.messages = failedSteps(failingRun)
		r.sweep()
		if len(r.h.agents.sent(protocol.ReqSendMessage)) != 0 || len(r.h.agents.sent(protocol.ReqSendQueued)) != 0 || len(cards(r.h)) != 1 {
			t.Fatalf("an agent that %s was sent to", name)
		}
	}
}

func TestANudgeIsOncePerRequestInALongTurn(t *testing.T) {
	r := newStuckRig(t, protocol.TrustHandle)
	r.messages = failedSteps(failingRun)
	r.sweep()
	// It recovers, and works on until the request is further back than is read.
	r.messages = []protocol.Message{{ID: "ok", Role: protocol.RoleTool, Tool: &protocol.Tool{Name: "Edit", Summary: "x", Status: protocol.ToolOK}}}
	r.sweep()
	r.messages = append(r.messages, failedSteps(failingRun)[1:]...)
	r.sweep()
	if sent := r.h.agents.sent(protocol.ReqSendMessage); len(sent) != 1 || len(cards(r.h)) != 1 {
		t.Fatalf("nudged %d times, %d cards", len(sent), len(cards(r.h)))
	}
}

func TestVariedWorkAndAFreshRequestAreNotStuck(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.messages = append(failedSteps(failingRun), protocol.Message{ID: "z", Role: protocol.RoleUser, Text: "Try the other way"})
	r.sweep()
	if len(cards(r.h)) != 0 {
		t.Fatal("the user's new message should start over")
	}
}

func TestQuietCountsLongerWhileACommandRuns(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.messages = []protocol.Message{
		{ID: "1", Role: protocol.RoleTool, Tool: &protocol.Tool{Name: "Bash", Summary: "make all", Status: protocol.ToolRunning}},
		// Started beside the build, and done long before it.
		{ID: "2", Role: protocol.RoleTool, Tool: &protocol.Tool{Name: "Read", Summary: "Makefile", Status: protocol.ToolOK}},
	}
	r.sweep()
	r.now = r.now.Add(30 * time.Minute)
	r.sweep()
	if len(cards(r.h)) != 0 {
		t.Fatal("a long build isn't quiet yet")
	}
	// The build ends: that is something happening, so the count starts over.
	r.messages[0].Tool = &protocol.Tool{Name: "Bash", Summary: "make all", Status: protocol.ToolOK}
	r.sweep()
	if len(cards(r.h)) != 0 {
		t.Fatal("called quiet the moment its build ended")
	}
	r.now = r.now.Add(quietAfter + time.Minute)
	r.sweep()
	if got := cards(r.h); len(got) != 1 || got[0].Card.Offer["reason"] != stuckQuiet || !strings.Contains(got[0].Card.Title, "21 min") {
		t.Fatalf("%+v", got)
	}
}

// A Claude session's LastActivityAt stays at the start of its turn. All 183
// quiet cards raised on one Mac were about agents hard at work.
func TestAnAgentAtWorkIsNotQuietHoweverLongItsTurn(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	for i := 0; i < 90; i++ {
		r.messages = append(r.messages, protocol.Message{ID: fmt.Sprint(i), Role: protocol.RoleAssistant, Text: "Still at it."})
		r.sweep()
		r.now = r.now.Add(time.Minute)
	}
	if got := cards(r.h); len(got) != 0 {
		t.Fatalf("%+v", got)
	}
}

func TestAThreadThatCannotBeReadSaysNothing(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.messages = failedSteps(failingRun)
	r.sweep()
	answer := r.h.agents.answer
	r.h.agents.answer = func(protocol.Request) protocol.Event { return protocol.Event{Type: protocol.EvtError, Error: "busy"} }
	for i := 0; i < 3; i++ {
		r.now = r.now.Add(quietAfter)
		r.sweep()
	}
	r.h.agents.answer = answer
	if got := cards(r.h); len(got) != 1 || got[0].Card.Offer["reason"] != stuckFailing {
		t.Fatalf("%+v", got)
	}
}

func TestSilenceIsCountedFromWhenItStartsWorking(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.sweep()
	r.session.State = protocol.StateIdle
	r.now = r.now.Add(3 * time.Hour)
	r.sweep()
	r.session.State = protocol.StateBusy
	r.now = r.now.Add(time.Minute)
	r.sweep()
	if got := cards(r.h); len(got) != 0 {
		t.Fatalf("the hours it was idle counted: %+v", got)
	}
}

func TestACardGoesWhenTheAgentGetsGoing(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.messages = failedSteps(failingRun)
	r.sweep()
	r.messages = append(r.messages, protocol.Message{ID: "ok", Role: protocol.RoleTool, Tool: &protocol.Tool{Name: "Edit", Summary: "x.go", Status: protocol.ToolOK}})
	r.sweep()
	if len(cards(r.h)) != 0 {
		t.Fatal("the card stayed")
	}
}

func TestNothingIsSaidOverAnAgentTheUserIsLookingAt(t *testing.T) {
	r := newStuckRig(t, protocol.TrustHandle)
	r.messages = failedSteps(failingRun)
	r.h.m.setViewing(context.Background(), "mac", []string{"a"})
	r.sweep()
	if len(r.h.agents.sent(protocol.ReqSendMessage)) != 0 || len(cards(r.h)) != 0 {
		t.Fatal("interrupted the user")
	}
}

func TestAFullContextOffersAFreshStart(t *testing.T) {
	r := newStuckRig(t, protocol.TrustHandle)
	r.session.ContextPercent = 95
	r.sweep()
	got := cards(r.h)
	if len(got) != 1 || got[0].Card.Offer["reason"] != stuckContext {
		t.Fatalf("%+v", got)
	}
	if len(r.h.agents.sent(protocol.ReqStartSession)) != 0 {
		t.Fatal("started one by itself")
	}
}

func TestALimitOffersAnotherAgentAndOnlyWhenItRanOut(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.session.State = protocol.StateIdle
	r.messages = []protocol.Message{{ID: "1", Role: protocol.RoleAssistant, Text: "The rate limit is fixed and the tests pass."}}
	r.sweep()
	if len(cards(r.h)) != 0 {
		t.Fatal("work about rate limits isn't a limit")
	}
	r.session.Limit = &protocol.Limit{Text: "You've hit your usage limit.", At: r.now.Add(-time.Hour).UnixMilli()}
	r.sweep()
	if len(cards(r.h)) != 0 {
		t.Fatal("an old limit was raised")
	}
	r.session.Limit = &protocol.Limit{Text: "You've hit your usage limit.", At: r.now.UnixMilli()}
	r.sweep()
	got := cards(r.h)
	if len(got) != 1 || got[0].Card.Offer["other"] != "codex" {
		t.Fatalf("%+v", got)
	}
}

func TestTakingUpTheOffers(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.messages = failedSteps(failingRun)
	r.sweep()
	card := cards(r.h)[0].Card
	if event := r.h.m.replyToCard(context.Background(), protocol.Request{CardID: card.ID, OptionKey: "nudge"}); event.Type == protocol.EvtError {
		t.Fatal(event.Error)
	}
	if sent := r.h.agents.sent(protocol.ReqSendMessage); len(sent) != 1 || sent[0].Text != nudgeText {
		t.Fatalf("%+v", sent)
	}
}

func TestAFreshStartCarriesTheWorkOver(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	folder := filepath.Join(home, "api")
	if err := os.MkdirAll(folder, 0o700); err != nil {
		t.Fatal(err)
	}
	r := newStuckRig(t, protocol.TrustSuggest)
	r.session.Cwd = folder
	r.session.ContextPercent = 95
	r.sweep()
	card := cards(r.h)[0].Card
	if event := r.h.m.replyToCard(context.Background(), protocol.Request{CardID: card.ID, OptionKey: "restart"}); event.Type == protocol.EvtError {
		t.Fatal(event.Error)
	}
	started := r.h.agents.sent(protocol.ReqStartSession)
	if len(started) != 1 || started[0].Kind != protocol.KindClaude || !strings.Contains(started[0].Text, "Carry on") {
		t.Fatalf("%+v", started)
	}
}

func TestLeavingAnOfferDoesNothing(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.messages = failedSteps(failingRun)
	r.sweep()
	card := cards(r.h)[0].Card
	r.h.m.replyToCard(context.Background(), protocol.Request{CardID: card.ID, OptionKey: "leave"})
	if len(r.h.agents.sent(protocol.ReqSendMessage)) != 0 || len(cards(r.h)) != 0 {
		t.Fatal("something happened")
	}
}

func TestANudgeIsOncePerRequest(t *testing.T) {
	r := newStuckRig(t, protocol.TrustHandle)
	r.messages = failedSteps(failingRun)
	r.sweep()
	// The nudge lands, the agent recovers, then fails again on the same request.
	r.messages = append(r.messages, protocol.Message{ID: "n", Role: protocol.RoleUser, Text: nudgeText},
		protocol.Message{ID: "ok", Role: protocol.RoleTool, Tool: &protocol.Tool{Name: "Edit", Summary: "x", Status: protocol.ToolOK}})
	r.sweep()
	for i := 0; i < failingRun; i++ {
		r.messages = append(r.messages, protocol.Message{ID: "again" + string(rune('a'+i)), Role: protocol.RoleTool, Tool: &protocol.Tool{Name: "Bash", Summary: "go vet", Status: protocol.ToolError}})
	}
	r.sweep()
	if sent := r.h.agents.sent(protocol.ReqSendMessage); len(sent) != 1 {
		t.Fatalf("nudged %d times", len(sent))
	}
	if got := cards(r.h); len(got) != 1 {
		t.Fatalf("the second time should be offered: %+v", got)
	}
}

func TestEditingAndTestingInTurnIsJustWork(t *testing.T) {
	r := newStuckRig(t, protocol.TrustHandle)
	for i := 0; i < 6; i++ {
		r.messages = append(r.messages,
			protocol.Message{ID: "e" + string(rune('a'+i)), Role: protocol.RoleTool, Tool: &protocol.Tool{Name: "Edit", Summary: "foo.go", Status: protocol.ToolOK}},
			protocol.Message{ID: "t" + string(rune('a'+i)), Role: protocol.RoleTool, Tool: &protocol.Tool{Name: "Bash", Summary: "go test ./...", Status: protocol.ToolOK}})
	}
	r.sweep()
	if len(cards(r.h)) != 0 || len(r.h.agents.sent(protocol.ReqSendMessage)) != 0 {
		t.Fatal("told a healthy agent it was stuck")
	}
}

func TestAnOfferDoesNotPauseAutonomousTurns(t *testing.T) {
	r := newStuckRig(t, protocol.TrustSuggest)
	r.messages = failedSteps(failingRun)
	r.sweep()
	if got := r.h.m.pausingCards(); len(got) != 0 {
		t.Fatalf("%+v", got)
	}
}
