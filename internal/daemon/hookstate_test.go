package daemon

import (
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/hook"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

func waitingDaemon(t *testing.T, at int64, until time.Duration) *Daemon {
	t.Helper()
	d := New(source.NewRegistry(), nil)
	d.hookStates["claude:s1"] = hookState{
		state: protocol.StateWaitingInput,
		at:    at,
		until: time.Now().Add(until),
	}
	return d
}

// Claude fires Notification both when it opens a permission prompt and when the
// prompt has merely sat idle. For a tmux session the pane settles which it was:
// discovery parses any real prompt, so no question means the agent is not
// blocked, and reporting "needs you" gives the user nothing to answer.
func TestIdleNotificationDoesNotPinATmuxSessionToNeedsYou(t *testing.T) {
	d := waitingDaemon(t, time.Now().UnixMilli(), hookWaitingGrace)

	got := d.applyHookStateLocked(protocol.Session{
		ID:     "claude:s1",
		State:  protocol.StateIdle,
		Inject: protocol.InjectTmux,
	}, time.Now())

	if got.State != protocol.StateIdle {
		t.Fatalf("state = %q, want idle — a pane with no question is not blocked", got.State)
	}
	if _, kept := d.hookStates["claude:s1"]; kept {
		t.Fatal("the lease survived, so the next sweep would report waiting again")
	}
}

// A real prompt still wins: discovery found a question, so the session is
// genuinely blocked regardless of what any hook said.
func TestAParsedQuestionStillReportsNeedsYou(t *testing.T) {
	d := waitingDaemon(t, time.Now().UnixMilli(), hookWaitingGrace)

	got := d.applyHookStateLocked(protocol.Session{
		ID:       "claude:s1",
		State:    protocol.StateWaitingInput,
		Inject:   protocol.InjectTmux,
		Question: &protocol.Question{ID: "q1", Prompt: "Allow?"},
	}, time.Now())

	if got.State != protocol.StateWaitingInput {
		t.Fatalf("state = %q, want waiting_input", got.State)
	}
	if _, kept := d.hookStates["claude:s1"]; !kept {
		t.Fatal("dropped the lease while the question is still on screen")
	}
}

// Sessions we cannot see into have only the hook to go on, so the lease is
// believed — but not forever.
func TestAWaitingLeaseExpiresForASessionWeCannotInspect(t *testing.T) {
	now := time.Now()
	d := waitingDaemon(t, now.UnixMilli(), hookWaitingGrace)
	session := protocol.Session{
		ID:     "claude:s1",
		State:  protocol.StateIdle,
		Inject: protocol.InjectHook,
	}

	if got := d.applyHookStateLocked(session, now); got.State != protocol.StateWaitingInput {
		t.Fatalf("state = %q, want waiting_input while the lease is live", got.State)
	}

	if got := d.applyHookStateLocked(session, now.Add(hookWaitingGrace+time.Minute)); got.State != protocol.StateIdle {
		t.Fatalf("state = %q, want idle once the lease has expired", got.State)
	}
	if _, kept := d.hookStates["claude:s1"]; kept {
		t.Fatal("an expired lease was retained")
	}
}

type hookCwdSink struct{ events []protocol.Event }

func (s *hookCwdSink) Send(event protocol.Event) error {
	s.events = append(s.events, event)
	return nil
}

func TestHookUpdatesSessionCwdImmediatelyAndHoldsLeaseAcrossStaleSweep(t *testing.T) {
	orig := t.TempDir()
	moved := t.TempDir()
	sink := &hookCwdSink{}
	d := New(source.NewRegistry(), sink)
	d.sessions["claude:s1"] = protocol.Session{ID: "claude:s1", Kind: protocol.KindClaude, Cwd: orig, State: protocol.StateIdle}

	d.handleHook(hook.Event{
		Kind:       protocol.KindClaude,
		Name:       hook.NameUserPromptSubmit,
		SessionID:  "claude:s1",
		Payload:    hook.Payload{Cwd: moved},
		ReceivedAt: time.Now().UnixMilli(),
	})

	if got := d.sessions["claude:s1"].Cwd; got != moved {
		t.Fatalf("session cwd = %q, want %q", got, moved)
	}
	if len(sink.events) == 0 || sink.events[len(sink.events)-1].Type != protocol.EvtSessionUpdate ||
		sink.events[len(sink.events)-1].Session.Cwd != moved {
		t.Fatalf("expected EvtSessionUpdate with moved cwd, got %+v", sink.events)
	}

	// A stale discovery snapshot still reporting orig is overridden while lease is live.
	stale := []protocol.Session{{ID: "claude:s1", Cwd: orig}}
	d.applyHookCwds(stale, time.Now())
	if stale[0].Cwd != moved {
		t.Fatalf("stale sweep cwd = %q, want %q", stale[0].Cwd, moved)
	}

	// Once discovery reports the moved cwd, the lease is cleared.
	fresh := []protocol.Session{{ID: "claude:s1", Cwd: moved}}
	d.applyHookCwds(fresh, time.Now())
	if _, kept := d.hookCwds["claude:s1"]; kept {
		t.Fatal("expected hookCwd lease to clear once discovery caught up")
	}
}

func TestMainCheckoutHookDoesNotClobberSiblingWorktree(t *testing.T) {
	root := t.TempDir()
	repo := filepath.Join(root, "repo")
	worktree := filepath.Join(root, "repo-feat")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	runGit := func(dir string, args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
		cmd.Env = append(os.Environ(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	runGit(repo, "init", "-q", "-b", "main")
	runGit(repo, "config", "user.email", "test@example.com")
	runGit(repo, "config", "user.name", "Test")
	if err := os.WriteFile(filepath.Join(repo, "main.go"), []byte("package main\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	runGit(repo, "add", "main.go")
	runGit(repo, "commit", "-qm", "initial")
	runGit(repo, "worktree", "add", "-q", "-b", "feat", worktree)

	sink := &hookCwdSink{}
	d := New(source.NewRegistry(), sink)
	d.sessions["claude:s1"] = protocol.Session{ID: "claude:s1", Kind: protocol.KindClaude, Cwd: worktree, State: protocol.StateBusy}

	// Hook arrives carrying the process's launch cwd (main checkout).
	d.handleHook(hook.Event{
		Kind:       protocol.KindClaude,
		Name:       hook.NameUserPromptSubmit,
		SessionID:  "claude:s1",
		Payload:    hook.Payload{Cwd: repo},
		ReceivedAt: time.Now().UnixMilli(),
	})

	if got := d.sessions["claude:s1"].Cwd; !sameDirPath(got, worktree) {
		t.Fatalf("session cwd clobbered to %q, want sibling worktree %q", got, worktree)
	}
	if _, leased := d.hookCwds["claude:s1"]; leased {
		t.Fatal("main checkout hook should not install a hookCwd lease over a sibling worktree")
	}
}
