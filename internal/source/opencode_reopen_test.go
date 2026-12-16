package source

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// fakeOpenCode puts an `opencode` first on PATH whose service, once started,
// is the one at url; version is what it says it is.
func fakeOpenCode(t *testing.T, version, serviceFile, url string) {
	t.Helper()
	bin := t.TempDir()
	script := fmt.Sprintf(`#!/bin/sh
case "$1" in
--version) echo %s ;;
service) printf '{"id":"x","version":"%s","url":"%s","pid":1,"password":"secret"}' > '%s' ;;
esac
`, version, version, url, serviceFile)
	if err := os.WriteFile(filepath.Join(bin, "opencode"), []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
}

// After the computer restarts nothing runs OpenCode's service, and its
// sessions are behind it. Reopening one starts it.
func TestOpenCodeReopensASessionOnceItsServiceIsStarted(t *testing.T) {
	fake := &ocServiceFake{}
	server := fake.start(t)
	src := openCodeServiceSource(t, server.URL, "secret")
	if err := os.Remove(src.serviceFile); err != nil {
		t.Fatal(err)
	}
	fakeOpenCode(t, "2.2.0", src.serviceFile, server.URL)
	ctx := context.Background()
	if sessions, err := src.Discover(ctx); err != nil || len(sessions) != 0 {
		t.Fatalf("with no service: %+v, %v", sessions, err)
	}

	const old = "opencode:ses_old"
	if err := src.Reopen(ctx, old); err != nil {
		t.Fatal(err)
	}
	sessions, err := src.Discover(ctx)
	if err != nil {
		t.Fatal(err)
	}
	var back *protocol.Session
	for i := range sessions {
		if sessions[i].ID == old {
			back = &sessions[i]
		}
	}
	// Idle for a week, and listed all the same: the user picked it up again.
	if back == nil || back.Inject != protocol.InjectAPI || back.State != protocol.StateIdle {
		t.Fatalf("after reopening: %+v", sessions)
	}
	if _, err := src.Inject(ctx, old, "carry on"); err != nil {
		t.Fatal(err)
	}
	if post := fake.lastPost(t); post.path != "/api/session/ses_old/prompt" || post.body["text"] != "carry on" {
		t.Fatalf("sent %+v", post)
	}
	if err := src.Reopen(ctx, "opencode:ses_never"); err == nil {
		t.Fatal("reopened a session OpenCode doesn't have")
	}
}

func TestOpenCodeOneSaysHowToCarryOn(t *testing.T) {
	src := openCodeServiceSource(t, "http://127.0.0.1:1", "secret")
	if err := os.Remove(src.serviceFile); err != nil {
		t.Fatal(err)
	}
	fakeOpenCode(t, "1.18.15", src.serviceFile, "http://127.0.0.1:1")
	if err := src.Reopen(context.Background(), "opencode:ses_1"); err == nil {
		t.Fatal("reopened a session with no OpenCode server to take it")
	}
}
