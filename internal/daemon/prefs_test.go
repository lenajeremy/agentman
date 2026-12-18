package daemon

import (
	"encoding/base64"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

var onePixelPNG = []byte("\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89")

func picture(data []byte, kind string) *protocol.PictureContent {
	return &protocol.PictureContent{Data: base64.StdEncoding.EncodeToString(data), Type: kind}
}

func TestProjectPrefsAreKeptAndShared(t *testing.T) {
	dir := t.TempDir()
	store := NewPrefsStore(dir)
	told := 0
	store.OnChange(func(protocol.Prefs) { told++ })
	project := "/Users/me/code/agentman"
	name := "  Agentman   app "
	if _, err := store.Change(protocol.PrefsChange{Project: project, Name: &name}, time.Now()); err != nil {
		t.Fatal(err)
	}
	hidden := true
	if _, err := store.Change(protocol.PrefsChange{Project: "/Users/me/code/old", Hidden: &hidden}, time.Now()); err != nil {
		t.Fatal(err)
	}
	prefs, err := store.Change(protocol.PrefsChange{Project: project, Picture: picture(onePixelPNG, "png")}, time.Now())
	if err != nil {
		t.Fatal(err)
	}
	pref := prefs.Projects[project]
	if pref.Name != "Agentman app" || !strings.HasSuffix(pref.Picture, ".png") || !prefs.Projects["/Users/me/code/old"].Hidden {
		t.Fatalf("prefs: %+v", prefs)
	}
	if told != 3 {
		t.Fatalf("every app told of each change: %d", told)
	}

	// Kept: a new daemon reads them back, and the picture with them.
	again := NewPrefsStore(dir)
	if again.Prefs().Projects[project] != pref {
		t.Fatalf("read back: %+v", again.Prefs())
	}
	got, err := again.Picture(project)
	if err != nil || got.Picture != pref.Picture || got.Type != "png" || got.Data != base64.StdEncoding.EncodeToString(onePixelPNG) {
		t.Fatalf("picture: %+v %v", got, err)
	}

	// A new picture replaces the old one's file; clearing it and the name
	// forgets the project.
	replaced, err := again.Change(protocol.PrefsChange{Project: project, Picture: picture(onePixelPNG, "png")}, time.Now())
	if err != nil || replaced.Projects[project].Picture == pref.Picture {
		t.Fatalf("replaced: %+v %v", replaced.Projects[project], err)
	}
	if _, err := os.Stat(filepath.Join(dir, "project-pictures", pref.Picture)); !os.IsNotExist(err) {
		t.Fatalf("the old picture is left: %v", err)
	}
	empty := ""
	if _, err := again.Change(protocol.PrefsChange{Project: project, ClearPicture: true}, time.Now()); err != nil {
		t.Fatal(err)
	}
	cleared, _ := again.Change(protocol.PrefsChange{Project: project, Name: &empty}, time.Now())
	if _, ok := cleared.Projects[project]; ok {
		t.Fatalf("nothing set is no entry: %+v", cleared.Projects)
	}
	if entries, _ := os.ReadDir(filepath.Join(dir, "project-pictures")); len(entries) != 0 {
		t.Fatalf("pictures left: %d", len(entries))
	}
}

func TestOnlyPicturesOfATilesSizeAreTaken(t *testing.T) {
	store := NewPrefsStore(t.TempDir())
	for _, bad := range []*protocol.PictureContent{
		picture([]byte("<svg/>"), "svg"),
		{Data: "not base64!", Type: "png"},
		picture(append(append([]byte{}, onePixelPNG...), make([]byte, MaxPictureBytes)...), "png"),
	} {
		if _, err := store.Change(protocol.PrefsChange{Project: "/p", Picture: bad}, time.Now()); err == nil {
			t.Fatalf("took %q…", bad.Data[:8])
		}
	}
	if _, err := store.Change(protocol.PrefsChange{}, time.Now()); err == nil {
		t.Fatal("a change to nothing")
	}
}

func TestAgentsArePinnedAndArchivedAsOnTheMac(t *testing.T) {
	store := NewPrefsStore(t.TempDir())
	now := time.UnixMilli(1_000_000)
	change := func(id, choice string) protocol.Prefs {
		prefs, err := store.Change(protocol.PrefsChange{SessionID: id, Choice: choice}, now)
		if err != nil {
			t.Fatal(err)
		}
		return prefs
	}
	change("a", "pin")
	prefs := change("b", "pin")
	if strings.Join(prefs.Pinned, ",") != "a,b" || prefs.Unarchived["a"] != now.UnixMilli() {
		t.Fatalf("pinned: %+v", prefs)
	}
	prefs = change("a", "archive")
	if strings.Join(prefs.Pinned, ",") != "b" || prefs.Archived["a"] != now.UnixMilli() || prefs.Unarchived["a"] != 0 {
		t.Fatalf("archiving lets the pin go: %+v", prefs)
	}
	prefs = change("a", "unarchive")
	if prefs.Archived["a"] != 0 || prefs.Unarchived["a"] == 0 {
		t.Fatalf("brought back: %+v", prefs)
	}
	if _, err := store.Change(protocol.PrefsChange{SessionID: "a", Choice: "delete"}, now); err == nil {
		t.Fatal("an unknown choice")
	}
}

// An agent looked at on one app is seen on every app: the latest look is
// kept, an older one changes nothing and tells no app, and the record goes
// with the agent when its id changes.
func TestWhatWasSeenIsSharedAndOnlyMovesOn(t *testing.T) {
	dir := t.TempDir()
	store := NewPrefsStore(dir)
	now := time.UnixMilli(1_000_000)
	told := 0
	store.OnChange(func(protocol.Prefs) { told++ })
	see := func(seen map[string]int64) protocol.Prefs {
		t.Helper()
		prefs, err := store.Change(protocol.PrefsChange{Seen: seen}, now)
		if err != nil {
			t.Fatal(err)
		}
		return prefs
	}
	prefs := see(map[string]int64{"a": 200, "b": 100})
	if prefs.Seen["a"] != 200 || prefs.Seen["b"] != 100 || told != 1 {
		t.Fatalf("seen %+v, told %d", prefs.Seen, told)
	}
	prefs = see(map[string]int64{"a": 150, "b": 100, "": 5, "c": 0})
	if prefs.Seen["a"] != 200 || len(prefs.Seen) != 2 || told != 1 {
		t.Fatalf("an older look moved it, or told the apps: %+v, told %d", prefs.Seen, told)
	}
	prefs = see(map[string]int64{"a": 300})
	if prefs.Seen["a"] != 300 || told != 2 {
		t.Fatalf("a later look: %+v, told %d", prefs.Seen, told)
	}
	if err := store.Move("a", "claude:a"); err != nil {
		t.Fatal(err)
	}
	if prefs = store.Prefs(); prefs.Seen["claude:a"] != 300 || prefs.Seen["a"] != 0 {
		t.Fatalf("moved: %+v", prefs.Seen)
	}

	many := map[string]int64{}
	for i := range maxSeen + 50 {
		many[fmt.Sprintf("agent-%d", i)] = int64(1000 + i)
	}
	prefs = see(many)
	if len(prefs.Seen) != maxSeen || prefs.Seen["agent-0"] != 0 || prefs.Seen[fmt.Sprintf("agent-%d", maxSeen+49)] == 0 {
		t.Fatalf("kept %d, the oldest %d", len(prefs.Seen), prefs.Seen["agent-0"])
	}
	if again := NewPrefsStore(dir).Prefs(); len(again.Seen) != maxSeen {
		t.Fatalf("read back %d", len(again.Seen))
	}
}

func TestTheMacsOwnPrefsComeOverOnce(t *testing.T) {
	store := NewPrefsStore(t.TempDir())
	mine := "Mine"
	if _, err := store.Change(protocol.PrefsChange{Project: "/both", Name: &mine}, time.Now()); err != nil {
		t.Fatal(err)
	}
	seed := protocol.PrefsSeed{
		Prefs: protocol.Prefs{
			Projects: map[string]protocol.ProjectPref{
				"/both": {Name: "From the Mac"},
				"/macs": {Name: "Site", Hidden: true},
			},
			Pinned:   []string{"x"},
			Archived: map[string]int64{"y": 5},
		},
		Pictures: map[string]protocol.PictureContent{"/macs": *picture(onePixelPNG, "png")},
	}
	prefs, err := store.Seed(seed)
	if err != nil {
		t.Fatal(err)
	}
	if prefs.Projects["/both"].Name != "Mine" || prefs.Projects["/macs"].Name != "Site" || !prefs.Projects["/macs"].Hidden ||
		prefs.Projects["/macs"].Picture == "" || prefs.Pinned[0] != "x" || prefs.Archived["y"] != 5 || !prefs.Seeded {
		t.Fatalf("seeded: %+v", prefs)
	}
	seed.Prefs.Projects["/new"] = protocol.ProjectPref{Name: "Late"}
	again, _ := store.Seed(seed)
	if _, ok := again.Projects["/new"]; ok {
		t.Fatal("a second seed changed things")
	}
}
