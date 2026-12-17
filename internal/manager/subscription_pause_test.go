package manager

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// pausing is a manager kept to Antigravity, whose runs refuse while refuse is
// set, and the number of runs made.
func pausing(t *testing.T, subscription string) (m *Manager, runs *int, refuse *bool, now *time.Time) {
	t.Helper()
	runs, refuse, now = new(int), new(bool), new(time.Time)
	*refuse, *now = true, time.Now()
	m, err := New(Config{
		Dir: t.TempDir(), Secrets: &memorySecrets{values: map[string]string{}}, Agents: &fakeAgents{},
		DetectSubscriptions: func() []protocol.SubscriptionOption {
			return []protocol.SubscriptionOption{{ID: subAgy, Name: "Antigravity", Available: true}}
		},
		NewSubscriptionModel: func(string) Model {
			return &cliModel{sub: subAgy, binary: "/usr/bin/false", home: t.TempDir(), run: func(_ context.Context, _ string, args []string, _ string, _ []string, _ string, onLine func(string)) (string, error) {
				if args[0] == "conversations" {
					return "", nil
				}
				*runs++
				if *refuse {
					for _, line := range agyOutOfCredits {
						onLine(line)
					}
					return "", nil
				}
				onLine(`{"event":"result","result":{"status":"SUCCESS","response":"Fixed the tests"}}`)
				return "", nil
			}}
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	m.now = func() time.Time { return *now }
	m.mu.Lock()
	m.settings.Subscription = subscription
	m.mu.Unlock()
	return m, runs, refuse, now
}

// Titles asked for over and over don't run a plan that is out of credits each
// time: once, and again when the pause is over.
func TestOwnWorkWaitsWhenThePlanIsOutOfCredits(t *testing.T) {
	for _, subscription := range []string{subAgy, ""} {
		m, runs, refuse, now := pausing(t, subscription)
		title := func(n string) protocol.Event {
			return m.toolsTitle(context.Background(), protocol.Request{Text: n, Steps: []protocol.Tool{{Name: "a"}, {Name: "b"}}})
		}
		for _, n := range []string{"1", "1", "2", "3"} {
			event := title(n)
			if event.Type != protocol.EvtError || !strings.Contains(event.Error, "out of AI credits") {
				t.Fatalf("%q: title = %+v, want it to say the plan is out of credits", subscription, event)
			}
		}
		if *runs != 1 {
			t.Fatalf("%q: ran %d times, want once", subscription, *runs)
		}

		*now = now.Add(subUnhealthyCooldown + time.Second)
		*refuse = false
		if event := title("1"); event.Preview != "Fixed the tests" {
			t.Fatalf("%q: after the pause: %+v", subscription, event)
		}
		if *runs != 2 {
			t.Fatalf("%q: ran %d times, want 2", subscription, *runs)
		}
	}
}

// What the user asks for is always tried, and working again ends the pause
// for Agentman's own work too.
func TestAskedWorkIsTriedDuringAPause(t *testing.T) {
	m, runs, refuse, _ := pausing(t, subAgy)
	router := engineRouter{m}
	if _, err := router.Stream(context.Background(), sayHi(), nil); err == nil {
		t.Fatal("want the refusal")
	}
	if _, err := m.CommitMessage(context.Background(), "+hello"); err == nil || !strings.Contains(err.Error(), "out of AI credits") {
		t.Fatalf("commit message: %v", err)
	}
	if *runs != 2 {
		t.Fatalf("ran %d times, want 2: the commit message was asked for", *runs)
	}
	*refuse = false
	if _, err := m.CommitMessage(context.Background(), "+hello"); err != nil {
		t.Fatal(err)
	}
	if _, err := router.Stream(context.Background(), sayHi(), nil); err != nil {
		t.Fatalf("after it worked again: %v", err)
	}
	if *runs != 4 {
		t.Fatalf("ran %d times, want 4", *runs)
	}
}

// Picking a subscription again, the same or another, starts afresh.
func TestChoosingASubscriptionEndsItsPause(t *testing.T) {
	m, runs, refuse, _ := pausing(t, subAgy)
	router := engineRouter{m}
	_, _ = router.Stream(context.Background(), sayHi(), nil)
	*refuse = false
	next := m.currentSettings()
	if event := m.setSettings(&next); event.Type == protocol.EvtError {
		t.Fatal(event.Error)
	}
	if _, err := router.Stream(context.Background(), sayHi(), nil); err != nil || *runs != 2 {
		t.Fatalf("err %v after %d runs", err, *runs)
	}
}

func TestRefusalsThatPauseASubscription(t *testing.T) {
	for detail, want := range map[string]string{
		"Your AI credits balance is too low to continue.":            "Antigravity is out of AI credits. Add credits, or pick another subscription in Settings.",
		"Credit balance is too low":                                  "Antigravity is out of AI credits. Add credits, or pick another subscription in Settings.",
		"RESOURCE_EXHAUSTED (code 429): Resource has been exhausted": "Antigravity hit its usage limit. Try again shortly or pick another subscription in Settings.",
		"You are not logged into Antigravity. Not logged in.":        "Antigravity isn't signed in. Run `agy` to sign in, or pick another subscription in Settings.",
	} {
		err := &subscriptionError{Sub: subAgy, Detail: detail}
		if !err.isAuthOrQuota() || err.UserMessage() != want {
			t.Errorf("%q: pauses %v, says %q", detail, err.isAuthOrQuota(), err.UserMessage())
		}
	}
	if (&subscriptionError{Sub: subAgy, Detail: "request failed: connection reset"}).isAuthOrQuota() {
		t.Error("a dropped connection is tried again at once")
	}
}
