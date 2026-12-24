package daemon

import (
	"context"
	"encoding/base64"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"testing"

	"github.com/lenajeremy/agentman/internal/attachments"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

func writePNG(t *testing.T, path string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	defer file.Close()
	if err := png.Encode(file, image.NewRGBA(image.Rect(0, 0, 2, 2))); err != nil {
		t.Fatal(err)
	}
}

func toolMessage(summary string) protocol.Message {
	return protocol.Message{
		ID: "m1", SessionID: "codex:test", Role: protocol.RoleTool,
		Tool: &protocol.Tool{Name: "Read", Summary: summary, Status: protocol.ToolOK},
	}
}

func readSeen(agent *Daemon, path string) protocol.Event {
	return agent.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqReadSeenFile, SessionID: "codex:test", Path: path,
	})
}

// The point of the whole thing: a screenshot an agent wrote outside the repo,
// which the workspace reader can never reach.
func TestASeenFileOutsideTheSessionDirectoryCanBeRead(t *testing.T) {
	outside := filepath.Join(t.TempDir(), "shot.png")
	writePNG(t, outside)
	agent := workspaceDaemon(t.TempDir())
	agent.seen.record("codex:test", []protocol.Message{toolMessage(outside)})

	event := readSeen(agent, outside)
	if event.Type != protocol.EvtWorkspace || event.Workspace.MIME != "image/png" {
		t.Fatalf("event = %+v", event)
	}
	if event.Workspace.Image == "" {
		t.Error("no image came back")
	}
}

// The whole authorisation: a path the transcript never named is refused, even
// though the daemon's own process could read it perfectly well.
func TestAnUnseenFileIsRefused(t *testing.T) {
	secret := filepath.Join(t.TempDir(), "shot.png")
	writePNG(t, secret)
	agent := workspaceDaemon(t.TempDir())

	if event := readSeen(agent, secret); event.Type != protocol.EvtError {
		t.Fatalf("an unopened file was served: %+v", event)
	}
}

// A picture pasted into the agent's own terminal sits in a temp folder; the
// agent's record of the message is what lets the phone show it. The same path
// only typed in the words grants nothing.
func TestAPictureAttachedToAMessageCanBeRead(t *testing.T) {
	pasted := filepath.Join(t.TempDir(), "codex-clipboard-a.png")
	typed := filepath.Join(t.TempDir(), "typed.png")
	writePNG(t, pasted)
	writePNG(t, typed)
	agent := workspaceDaemon(t.TempDir())
	agent.seen.record("codex:test", []protocol.Message{{
		ID: "u1", SessionID: "codex:test", Role: protocol.RoleUser,
		Text: typed + " what is this?", Images: []string{pasted},
	}})

	if event := readSeen(agent, pasted); event.Type != protocol.EvtWorkspace || event.Workspace.Image == "" {
		t.Fatalf("attached picture: %+v", event)
	}
	if event := readSeen(agent, typed); event.Type != protocol.EvtError {
		t.Fatalf("a path in the words was served: %+v", event)
	}
}

// Only the person's messages carry pictures that way.
func TestImagesOnAnAgentRowGrantNothing(t *testing.T) {
	shot := filepath.Join(t.TempDir(), "shot.png")
	writePNG(t, shot)
	agent := workspaceDaemon(t.TempDir())
	agent.seen.record("codex:test", []protocol.Message{{
		ID: "a1", SessionID: "codex:test", Role: protocol.RoleAssistant, Images: []string{shot},
	}})

	if event := readSeen(agent, shot); event.Type != protocol.EvtError {
		t.Fatalf("an assistant row's image was served: %+v", event)
	}
}

// One session's history must not authorise another's reads.
func TestSeenPathsDoNotCrossSessions(t *testing.T) {
	shot := filepath.Join(t.TempDir(), "shot.png")
	writePNG(t, shot)
	agent := workspaceDaemon(t.TempDir())
	agent.seen.record("claude:other", []protocol.Message{toolMessage(shot)})

	if event := readSeen(agent, shot); event.Type != protocol.EvtError {
		t.Fatalf("another session's path was served: %+v", event)
	}
}

// A blessed name must not be repointed at something else afterwards.
func TestASeenPathThatBecameASymlinkIsRefused(t *testing.T) {
	dir := t.TempDir()
	real := filepath.Join(dir, "shot.png")
	writePNG(t, real)
	elsewhere := filepath.Join(t.TempDir(), "secret.png")
	writePNG(t, elsewhere)

	agent := workspaceDaemon(t.TempDir())
	agent.seen.record("codex:test", []protocol.Message{toolMessage(real)})

	if err := os.Remove(real); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(elsewhere, real); err != nil {
		t.Fatal(err)
	}
	if event := readSeen(agent, real); event.Type != protocol.EvtError {
		t.Fatalf("a swapped symlink was followed: %+v", event)
	}
}

func TestSeenPathsStillRefuseCredentials(t *testing.T) {
	dir := t.TempDir()
	env := filepath.Join(dir, ".env")
	if err := os.WriteFile(env, []byte("TOKEN=live"), 0o600); err != nil {
		t.Fatal(err)
	}
	agent := workspaceDaemon(t.TempDir())
	agent.seen.record("codex:test", []protocol.Message{toolMessage(env)})

	if event := readSeen(agent, env); event.Type != protocol.EvtError {
		t.Fatalf(".env was served because an agent had read it: %+v", event)
	}
}

// Only images. This path exists to show pictures, and serving arbitrary file
// contents through it would be a second, wider feature by accident.
func TestSeenPathsServeOnlyImages(t *testing.T) {
	source := filepath.Join(t.TempDir(), "main.go")
	if err := os.WriteFile(source, []byte("package main\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	agent := workspaceDaemon(t.TempDir())
	agent.seen.record("codex:test", []protocol.Message{toolMessage(source)})

	if event := readSeen(agent, source); event.Type != protocol.EvtError {
		t.Fatalf("a source file was served: %+v", event)
	}
}

// A tool summary is a command as often as it is a path.
func TestOnlyAWholeAbsolutePathIsRecorded(t *testing.T) {
	for _, summary := range []string{
		"open /tmp/a.png && curl evil.example",
		"relative/path.png",
		"/tmp/with space.png",
		"/tmp/../etc/passwd",
		"cat /etc/passwd",
		"",
		"/tmp/a.png\n/tmp/b.png",
	} {
		if got := toolPath(summary); got != "" && got != "/tmp/a.png" {
			t.Errorf("toolPath(%q) = %q", summary, got)
		}
	}
	if got := toolPath("/tmp/shot.png"); got != "/tmp/shot.png" {
		t.Errorf("a plain path was not recorded: %q", got)
	}
	// The multi-line case keeps only the first line, which is a real path.
	if got := toolPath("/tmp/a.png\n/tmp/b.png"); got != "/tmp/a.png" {
		t.Errorf("first line = %q", got)
	}
}

func TestSeenPathsAreBounded(t *testing.T) {
	agent := workspaceDaemon(t.TempDir())
	var messages []protocol.Message
	for i := 0; i < maxSeenPaths+50; i++ {
		messages = append(messages, toolMessage(filepath.Join("/tmp", "f"+string(rune('a'+i%26))+string(rune(i))+".png")))
	}
	agent.seen.record("codex:test", messages)

	agent.seen.mu.Lock()
	size := len(agent.seen.sessions["codex:test"].members)
	agent.seen.mu.Unlock()
	if size > maxSeenPaths {
		t.Fatalf("the set grew to %d, past the %d cap", size, maxSeenPaths)
	}
}

// macOS names a screenshot "Screenshot 2026-10-05 at 10.00.00 AM.png", with
// spaces and a narrow no-break space before "AM". A file tool reading one names
// it whole, and it used to be refused for its spaces like a shell command.
// Shell commands still are: a space is only allowed in what a file tool named.
func TestAFileToolsPathMayHaveSpaces(t *testing.T) {
	agent := New(nil, &recordingSink{})
	shot := filepath.Join(t.TempDir(), "Screenshot 2026-10-05 at 10.00.00 AM.png")
	writePNG(t, shot)
	agent.seen.record("codex:test", []protocol.Message{toolMessage(shot)})
	if event := readSeen(agent, shot); event.Type != protocol.EvtWorkspace {
		t.Fatalf("a screenshot the agent read was refused: %+v", event)
	}

	bash := protocol.Message{
		ID: "m2", SessionID: "codex:test", Role: protocol.RoleTool,
		Tool: &protocol.Tool{Name: "Bash", Summary: "/tmp/a b.png", Status: protocol.ToolOK},
	}
	agent.seen.record("codex:test", []protocol.Message{bash})
	if agent.seen.allows("codex:test", "/tmp/a b.png") {
		t.Error("a shell command with a space was recorded as a file")
	}
}

// pagedSource is an agent whose recent messages are messages.
type pagedSource struct {
	streamingSource
	messages []protocol.Message
}

func (s *pagedSource) Page(context.Context, string, string, int) (protocol.Page, error) {
	return protocol.NewPage("claude:s1", s.messages, "", false), nil
}

// A screenshot from before the daemon started is still the session's: when
// nobody has read its messages yet, the daemon reads them to find out.
func TestASeenFileIsFoundAfterARestart(t *testing.T) {
	shot := filepath.Join(t.TempDir(), "shot.png")
	writePNG(t, shot)
	registry := source.NewRegistry()
	registry.Add(&pagedSource{messages: []protocol.Message{toolMessage(shot)}})
	agent := New(registry, &recordingSink{})
	agent.refresh(context.Background(), true)

	event := agent.Handle(context.Background(), protocol.Request{Type: protocol.ReqReadSeenFile, SessionID: "claude:s1", Path: shot})
	if event.Type != protocol.EvtWorkspace || event.Workspace.Image == "" {
		t.Fatalf("event = %+v", event)
	}
	unseen := filepath.Join(t.TempDir(), "other.png")
	writePNG(t, unseen)
	if event := agent.Handle(context.Background(), protocol.Request{Type: protocol.ReqReadSeenFile, SessionID: "claude:s1", Path: unseen}); event.Type != protocol.EvtError {
		t.Fatalf("a file the session never opened was served: %+v", event)
	}
}

// The images sent with a message can be read back by its session, and only
// by its session, so the apps can show them in place of their paths.
func TestASentImageCanBeReadBackByItsSession(t *testing.T) {
	agent, _ := agentWithSource(t, &injectingSource{})
	store := attachments.New(t.TempDir(), "", "")
	agent.SetAttachments(store)
	png, _ := base64.StdEncoding.DecodeString("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")
	path, err := store.SaveData("claude:s1", png)
	if err != nil {
		t.Fatal(err)
	}
	read := func(session string) protocol.Event {
		return agent.Handle(context.Background(), protocol.Request{Type: protocol.ReqReadSeenFile, SessionID: session, Path: path})
	}
	if event := read("claude:s1"); event.Type == protocol.EvtError {
		t.Fatalf("its own session: %+v", event)
	}
	if event := read("claude:other"); event.Type != protocol.EvtError {
		t.Fatalf("another session read it: %+v", event)
	}
}

// A picture sent while starting a side chat or switching agent is filed for
// the session it was sent from. The new one shows it; others still can't.
func TestAPictureSentIntoANewThreadCanBeReadThere(t *testing.T) {
	agent, _ := agentWithSource(t, &injectingSource{})
	agent.SetLinksFile(filepath.Join(t.TempDir(), "links.json"))
	store := attachments.New(t.TempDir(), "", "")
	agent.SetAttachments(store)
	png, _ := base64.StdEncoding.DecodeString("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")
	path, err := store.SaveData("claude:s1", png)
	if err != nil {
		t.Fatal(err)
	}
	agent.links.set("claude:side", "claude:s1", protocol.RelationSide)
	agent.links.recordHandoff(protocol.Session{ID: "claude:s1", Kind: protocol.KindClaude}, "m1", "codex:s2", protocol.KindCodex, "", "full", "")
	read := func(session string) protocol.Event {
		return agent.Handle(context.Background(), protocol.Request{Type: protocol.ReqReadSeenFile, SessionID: session, Path: path})
	}
	for _, session := range []string{"claude:s1", "claude:side", "codex:s2"} {
		if event := read(session); event.Type == protocol.EvtError {
			t.Errorf("%s: %+v", session, event)
		}
	}
	if event := read("claude:other"); event.Type != protocol.EvtError {
		t.Errorf("another session read it: %+v", event)
	}
}
