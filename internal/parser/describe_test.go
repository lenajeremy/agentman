package parser

import "testing"

func TestDescribeToolSaysWhatAStepDid(t *testing.T) {
	cases := []struct{ name, summary, own, want string }{
		// The agent's own words, turned into what happened.
		{"Bash", "git commit -qam x", "Commit the rename lookup fix", "Committed the rename lookup fix"},
		{"Bash", "lsof -nP -iTCP:8099", "Check the relay is listening on 8099", "Checked the relay is listening on 8099"},
		{"Bash", "go build ./...", "Rebuild the daemon and start the sandbox", "Rebuilt the daemon and started the sandbox"},
		{"Bash", "pkill x", "Restart the test daemon and reopen the project", "Restarted the test daemon and reopened the project"},
		{"Bash", "axe tap", "Open Review from the task and tap Commit", "Opened Review from the task and tapped Commit"},
		{"Bash", "axe screenshot", "Stop the test daemon and screenshot Today offline", "Stopped the test daemon and screenshotted Today offline"},
		{"Bash", "axe screenshot", "Screenshot the board", "Screenshotted the board"},
		{"Bash", "ls", "Compare Today and Projects", "Compared Today and Projects"},
		{"Bash", "rm -rf build", "Remove the old build", "Removed the old build"},
		{"Bash", "x", "Copy the app aside", "Copied the app aside"},
		{"Bash", "x", "Stop the sandbox", "Stopped the sandbox"},
		{"Bash", "x", "Run the Swift tests", "Ran the Swift tests"},
		{"Bash", "x", "Find where the daemon sends messages", "Found where the daemon sends messages"},
		{"Bash", "x", "Already checked", "Already checked"},
		{"Bash", "x", "The tests", "The tests"},
		// File tools.
		{"Edit", "/Users/me/agentman/internal/manager/tools.go", "", "Edited tools.go"},
		{"Read", "/tmp/shot.png", "", "Looked at shot.png"},
		{"Read", "/Users/me/.agentman/images/s/72v33m2m3pjbqp54.jpg", "", "Looked at an image"},
		{"Read", "/tmp/notes.md", "", "Read notes.md"},
		{"Write", "/tmp/new.md", "", "Wrote new.md"},
		{"Grep", "toolPath", "", "Searched for “toolPath”"},
		{"WebFetch", "https://www.example.com/docs", "", "Fetched a page from example.com"},
		// Commands without a description: Codex, OpenCode and the rest.
		{"exec_command", `git commit -qm "Show sent images on the phone"`, "", "Committed “Show sent images on the phone”"},
		{"exec_command", "cd /repo && go test -race ./internal/...", "", "Ran the Go tests"},
		{"shell", "GOFLAGS=-mod=mod go vet ./...", "", "Checked the Go code"},
		{"exec_command", "sed -n 1,40p internal/daemon/daemon.go", "", "Read daemon.go"},
		{"exec_command", "rm -rf desktop/build", "", "Removed build"},
		{"exec_command", "npm test 2>&1 | tail", "", "Ran the tests"},
		{"exec_command", "xcodebuild -scheme App test", "", "Ran the app's tests"},
		{"exec_command", "curl -fsS http://localhost:8099/health", "", "Called localhost:8099"},
		{"exec_command", "frobnicate --all", "", "Ran frobnicate"},
	}
	for _, c := range cases {
		if got := DescribeTool(c.name, c.summary, c.own); got != c.want {
			t.Errorf("DescribeTool(%q, %q, %q) = %q, want %q", c.name, c.summary, c.own, got, c.want)
		}
	}
}

// Claude Code's note that a background task ended arrives as the user's
// words, XML and all; it reads as a quiet notice of what finished.
func TestABackgroundTaskNoteIsANotice(t *testing.T) {
	p := NewClaudeParser("claude:s")
	line := `{"type":"user","uuid":"u1","timestamp":"2026-10-24T20:00:00Z","message":{"role":"user","content":"<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n<summary>Background command \"Rebuild the app\" completed (exit code 0)</summary>\n</task-notification>"}}`
	msgs := p.Parse(line, 0)
	if len(msgs) != 1 || msgs[0].Role != "system" || msgs[0].Text != `Background command "Rebuild the app" completed (exit code 0)` {
		t.Fatalf("got %+v", msgs)
	}
}

func TestEveryClauseOfAnInstructionIsPut(t *testing.T) {
	for own, want := range map[string]string{
		"Install pdf-lib and run the tests":      "Installed pdf-lib and ran the tests",
		"Build the app, then push it":            "Built the app, then pushed it",
		"Read a.go and b.go":                     "Read a.go and b.go",
		"Check the logs and fix the failing one": "Checked the logs and fixed the failing one",
		"Run the tests":                          "Ran the tests",
		"Compare old and new":                    "Compared old and new",
	} {
		if got := DescribeTool("Bash", "x", own); got != want {
			t.Errorf("DescribeTool(%q) = %q, want %q", own, got, want)
		}
	}
}
