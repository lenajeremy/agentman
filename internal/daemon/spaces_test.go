package daemon

import (
	"context"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/push"
)

func text(s string) *string { return &s }

func change(t *testing.T, store *PrefsStore, c protocol.PrefsChange) protocol.Prefs {
	t.Helper()
	prefs, err := store.Change(c, time.Now())
	if err != nil {
		t.Fatalf("%+v: %v", c, err)
	}
	return prefs
}

func spaceNamed(prefs protocol.Prefs, name string) string {
	for _, space := range prefs.Spaces {
		if space.Name == name {
			return space.ID
		}
	}
	return ""
}

// Spaces sort projects, follow the user from app to app, and keep agents
// outside the one they are in quiet unless asked otherwise.
func TestSpacesSortProjectsAndKeepTheRestQuiet(t *testing.T) {
	dir := t.TempDir()
	store := NewPrefsStore(dir)
	told := 0
	store.OnChange(func(protocol.Prefs) { told++ })
	const site, api, blog, fresh = "/code/site", "/code/api", "/code/blog", "/code/fresh"

	// The first space takes in every project, so it isn't empty.
	prefs := change(t, store, protocol.PrefsChange{EditSpace: &protocol.Space{Name: " Work ", Icon: "💼"}, Projects: []string{site, api}})
	work := spaceNamed(prefs, "Work")
	if work == "" || prefs.Spaces[0].Icon != "💼" || prefs.Projects[site].Space != work || prefs.Projects[api].Space != work {
		t.Fatalf("after making Work: %+v", prefs)
	}
	// A later one takes in only what is in no space yet.
	prefs = change(t, store, protocol.PrefsChange{EditSpace: &protocol.Space{Name: "Personal"}, Projects: []string{site, blog}})
	personal := spaceNamed(prefs, "Personal")
	if prefs.Projects[site].Space != work || prefs.Projects[blog].Space != personal {
		t.Fatalf("a new space took a project from another: %+v", prefs.Projects)
	}
	prefs = change(t, store, protocol.PrefsChange{Project: api, Space: &personal})
	if prefs.Projects[api].Space != personal {
		t.Fatal("api didn't move to Personal")
	}

	// In every space, nothing is quiet and a new project stays in none.
	store.Place(fresh)
	if store.Quiet(site) || store.Prefs().Projects[fresh].Space != "" {
		t.Fatal("in every space, a project was quiet or placed")
	}
	prefs = change(t, store, protocol.PrefsChange{EnterSpace: &personal})
	if prefs.Space != personal {
		t.Fatal("not in Personal")
	}
	store.Place(fresh)
	store.Place(site)
	if got := store.Prefs().Projects; got[fresh].Space != personal || got[site].Space != work {
		t.Fatalf("placing: %+v", got)
	}
	if !store.Quiet(site) || store.Quiet(api) || store.Quiet(fresh) {
		t.Fatal("quiet should be what is outside Personal")
	}
	change(t, store, protocol.PrefsChange{NotifyAllSpaces: yes()})
	if store.Quiet(site) {
		t.Fatal("asked to hear from every space, Work was still quiet")
	}

	prefs = change(t, store, protocol.PrefsChange{EditSpace: &protocol.Space{ID: work, Name: "Office", Icon: "🏢"}})
	prefs = change(t, store, protocol.PrefsChange{SpaceOrder: []string{personal, work}})
	if prefs.Spaces[0].ID != personal || prefs.Spaces[1].Name != "Office" || prefs.Spaces[1].Icon != "🏢" {
		t.Fatalf("renamed and reordered: %+v", prefs.Spaces)
	}

	// What can't be done says so and changes nothing.
	before := told
	for _, bad := range []protocol.PrefsChange{
		{EditSpace: &protocol.Space{Name: "  "}},
		{EditSpace: &protocol.Space{Name: "Icons", Icon: strings.Repeat("🙂", 17)}},
		{EnterSpace: text("space-gone")},
		{Project: site, Space: text("space-gone")},
		{SpaceOrder: []string{work}},
		{SpaceOrder: []string{work, work}},
		{RemoveSpace: "space-gone"},
	} {
		if _, err := store.Change(bad, time.Now()); err == nil {
			t.Errorf("%+v was taken", bad)
		}
	}
	if told != before {
		t.Fatal("a refused change was told to the apps")
	}

	// Removing the space the user is in leaves its projects in none and the
	// user in every space.
	prefs = change(t, store, protocol.PrefsChange{RemoveSpace: personal})
	if prefs.Space != "" || len(prefs.Spaces) != 1 || prefs.Projects[api].Space != "" || prefs.Projects[fresh].Space != "" {
		t.Fatalf("after removing Personal: %+v", prefs)
	}
	if _, kept := prefs.Projects[fresh]; kept {
		t.Fatal("a project with nothing set was kept")
	}

	// It is all there after a restart.
	again := NewPrefsStore(dir).Prefs()
	if len(again.Spaces) != 1 || again.Spaces[0].Name != "Office" || again.Projects[site].Space != work || !again.NotifyAllSpaces {
		t.Fatalf("read back: %+v", again)
	}
}

func TestThereAreNineSpacesAtMost(t *testing.T) {
	store := NewPrefsStore(t.TempDir())
	for i := 0; i < maxSpaces; i++ {
		change(t, store, protocol.PrefsChange{EditSpace: &protocol.Space{Name: "Space"}})
	}
	if _, err := store.Change(protocol.PrefsChange{EditSpace: &protocol.Space{Name: "One more"}}, time.Now()); err == nil {
		t.Fatal("a tenth space was made")
	}
}

// An agent outside the space the user is in sends no notification, its own
// or Agentman's about it, until they hear from every space again.
func TestAgentsOutsideTheSpaceKeepQuiet(t *testing.T) {
	stub := newExpoStub(t)
	agent, _, scripted := pushedDaemon(t, stub, push.Config{})
	registerPhones(t, agent)
	var quiet atomic.Bool
	quiet.Store(true)
	agent.SetQuiet(func(string) bool { return quiet.Load() })
	ctx := context.Background()

	agent.refresh(ctx, true)
	scripted.set(protocol.StateIdle)
	agent.refresh(ctx, false)
	agent.AlertAgentman(protocol.ManagerEntry{ID: "b1", Role: "brief", Text: "Tests pass.", SessionID: "opencode:s1"})
	time.Sleep(300 * time.Millisecond)
	if sent := stub.wait(t, 0); len(sent) != 0 {
		t.Fatalf("a quiet agent sent %d notifications", len(sent))
	}
	// Agentman's word about nothing in particular isn't any space's.
	agent.AlertAgentman(protocol.ManagerEntry{ID: "r1", Role: "assistant", Text: "Morning."})
	if sent := stub.wait(t, 2); len(sent) != 2 {
		t.Fatalf("Agentman's own reply reached %d phones, want 2", len(sent))
	}

	quiet.Store(false)
	scripted.set(protocol.StateBusy)
	agent.refresh(ctx, false)
	scripted.set(protocol.StateIdle)
	agent.refresh(ctx, false)
	if sent := stub.wait(t, 4); len(sent) != 4 {
		t.Fatalf("back in its space, a finished turn reached %d phones in all, want 4", len(sent))
	}
}

// An agent started from an app, in a space, puts its project in that space
// when it is in none, so the agent shows where the user is.
func TestAnAgentStartedInASpaceBringsItsProject(t *testing.T) {
	d := &Daemon{}
	d.place(t.TempDir()) // with nothing to place it, nothing happens
	var placed string
	d.SetPlace(func(project string) { placed = project })
	dir := t.TempDir()
	d.place(dir)
	if want := d.projectOf(dir); placed != want || want == "" {
		t.Fatalf("placed %q, want %q", placed, want)
	}
}
