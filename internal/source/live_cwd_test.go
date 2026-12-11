package source

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/tmux"
)

func makeGitRepoWithWorktree(t *testing.T) (repo, worktree string) {
	t.Helper()
	root := t.TempDir()
	repo = filepath.Join(root, "repo")
	worktree = filepath.Join(root, "repo-feat")
	if err := os.MkdirAll(repo, 0o755); err != nil {
		t.Fatal(err)
	}
	run := func(dir string, args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
		cmd.Env = append(os.Environ(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	run(repo, "init", "-q", "-b", "main")
	run(repo, "config", "user.email", "test@example.com")
	run(repo, "config", "user.name", "Test")
	if err := os.WriteFile(filepath.Join(repo, "main.go"), []byte("package main\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	run(repo, "add", "main.go")
	run(repo, "commit", "-qm", "initial")
	run(repo, "worktree", "add", "-q", "-b", "feat", worktree)
	return repo, worktree
}

func TestClaudeLiveCwdTracksTranscriptProcessAndSiblingWorktree(t *testing.T) {
	home := t.TempDir()
	repo, worktree := makeGitRepoWithWorktree(t)

	sessionID := "11111111-2222-3333-4444-555555555555"
	sessionsDir := filepath.Join(home, ".claude", "sessions")
	if err := os.MkdirAll(sessionsDir, 0o755); err != nil {
		t.Fatal(err)
	}
	reg, _ := json.Marshal(map[string]any{
		"pid": os.Getpid(), "sessionId": sessionID, "cwd": repo,
		"startedAt": time.Now().UnixMilli(), "status": "idle",
	})
	if err := os.WriteFile(filepath.Join(sessionsDir, strconv.Itoa(os.Getpid())+".json"), reg, 0o600); err != nil {
		t.Fatal(err)
	}

	transcriptDir := filepath.Join(home, ".claude", "projects", claudeProjectSlug(repo))
	if err := os.MkdirAll(transcriptDir, 0o755); err != nil {
		t.Fatal(err)
	}
	transcript := filepath.Join(transcriptDir, sessionID+".jsonl")

	src, err := NewClaudeSource(home)
	if err != nil {
		t.Fatal(err)
	}
	src.listPanes = func(context.Context) ([]tmux.Session, error) { return nil, nil }
	src.snapshotProcesses = func(context.Context) (*tmux.ProcessTree, error) { return nil, nil }
	src.processArgs = func(context.Context, []int) map[int]string { return nil }

	var fakeProcCwd string
	src.processCwd = func(int) string { return fakeProcCwd }

	// 1. Transcript records live cwd moving into worktree (EnterWorktree / Bash cd).
	writeLines := func(lines ...string) {
		t.Helper()
		var body string
		for _, l := range lines {
			body += l + "\n"
		}
		if err := os.WriteFile(transcript, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		future := time.Now().Add(time.Second)
		_ = os.Chtimes(transcript, future, future)
	}
	rec := func(v any) string {
		b, _ := json.Marshal(v)
		return string(b)
	}

	writeLines(
		rec(map[string]any{"type": "user", "cwd": repo, "isSidechain": false}),
		rec(map[string]any{"type": "assistant", "cwd": worktree, "isSidechain": false}),
		// Sidechain in another folder must NOT hijack main session cwd.
		rec(map[string]any{"type": "assistant", "cwd": repo, "isSidechain": true}),
	)

	got, err := src.Discover(context.Background())
	if err != nil || len(got) != 1 {
		t.Fatalf("discover: %v %+v", err, got)
	}
	if !sameDirectory(got[0].Cwd, worktree) {
		t.Fatalf("cwd = %q, want %q", got[0].Cwd, worktree)
	}

	// 2. Transcript returns to repo, but OS process chdir moved to worktree.
	writeLines(rec(map[string]any{"type": "user", "cwd": repo, "isSidechain": false}))
	fakeProcCwd = worktree
	got, err = src.Discover(context.Background())
	if err != nil || len(got) != 1 {
		t.Fatalf("discover: %v %+v", err, got)
	}
	if !sameDirectory(got[0].Cwd, worktree) {
		t.Fatalf("process cwd = %q, want %q", got[0].Cwd, worktree)
	}

	// 3. Process returns to repo, Claude edits a file inside sibling worktree without chdir.
	fakeProcCwd = ""
	writeLines(
		rec(map[string]any{"type": "user", "cwd": repo, "isSidechain": false}),
		rec(map[string]any{
			"type": "assistant", "cwd": repo, "isSidechain": false,
			"message": map[string]any{
				"role": "assistant",
				"content": []any{
					map[string]any{
						"type": "tool_use", "id": "t1", "name": "Edit",
						"input": map[string]any{"file_path": filepath.Join(worktree, "main.go")},
					},
				},
			},
		}),
	)
	got, err = src.Discover(context.Background())
	if err != nil || len(got) != 1 {
		t.Fatalf("discover: %v %+v", err, got)
	}
	if !sameDirectory(got[0].Cwd, worktree) {
		t.Fatalf("worktree edit cwd = %q, want %q", got[0].Cwd, worktree)
	}

	// 4. Editing back in main checkout returns session cwd to repo.
	writeLines(
		rec(map[string]any{
			"type": "assistant", "cwd": repo, "isSidechain": false,
			"message": map[string]any{
				"role": "assistant",
				"content": []any{
					map[string]any{
						"type": "tool_use", "id": "t1", "name": "Edit",
						"input": map[string]any{"file_path": filepath.Join(worktree, "main.go")},
					},
				},
			},
		}),
		rec(map[string]any{
			"type": "assistant", "cwd": repo, "isSidechain": false,
			"message": map[string]any{
				"role": "assistant",
				"content": []any{
					map[string]any{
						"type": "tool_use", "id": "t2", "name": "Edit",
						"input": map[string]any{"file_path": filepath.Join(repo, "main.go")},
					},
				},
			},
		}),
	)
	got, err = src.Discover(context.Background())
	if err != nil || len(got) != 1 {
		t.Fatalf("discover: %v %+v", err, got)
	}
	if !sameDirectory(got[0].Cwd, repo) {
		t.Fatalf("returned cwd = %q, want %q", got[0].Cwd, repo)
	}
}

func TestCodexLiveCwdTracksTurnContextAndSiblingWorktree(t *testing.T) {
	home := t.TempDir()
	repo, worktree := makeGitRepoWithWorktree(t)

	now := time.Now()
	dayDir := filepath.Join(home, ".codex", "sessions", now.Format("2006"), now.Format("01"), now.Format("02"))
	if err := os.MkdirAll(dayDir, 0o755); err != nil {
		t.Fatal(err)
	}
	rollout := filepath.Join(dayDir, "rollout-2026-test.jsonl")

	rec := func(v any) string {
		b, _ := json.Marshal(v)
		return string(b)
	}
	writeLines := func(lines ...string) {
		t.Helper()
		var body string
		for _, l := range lines {
			body += l + "\n"
		}
		if err := os.WriteFile(rollout, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
		future := time.Now().Add(time.Second)
		_ = os.Chtimes(rollout, future, future)
	}

	src, err := NewCodexSource(home)
	if err != nil {
		t.Fatal(err)
	}
	src.processCheck = func(context.Context) bool { return true }
	src.listPanes = func(context.Context) ([]tmux.Session, error) { return nil, nil }
	src.processCwd = func(int) string { return "" }

	// 1. turn_context updates cwd.
	writeLines(
		rec(map[string]any{"type": "session_meta", "payload": map[string]any{"id": "thread-1", "cwd": repo, "timestamp": now.Format(time.RFC3339Nano)}}),
		rec(map[string]any{"type": "turn_context", "payload": map[string]any{"cwd": worktree, "model": "gpt-5"}}),
	)
	got, err := src.Discover(context.Background())
	if err != nil || len(got) != 1 {
		t.Fatalf("discover: %v %+v", err, got)
	}
	if !sameDirectory(got[0].Cwd, worktree) {
		t.Fatalf("turn_context cwd = %q, want %q", got[0].Cwd, worktree)
	}

	// 2. FileChange in sibling worktree when turn_context stays at repo.
	writeLines(
		rec(map[string]any{"type": "session_meta", "payload": map[string]any{"id": "thread-1", "cwd": repo, "timestamp": now.Format(time.RFC3339Nano)}}),
		rec(map[string]any{"type": "turn_context", "payload": map[string]any{"cwd": repo, "model": "gpt-5"}}),
		rec(map[string]any{
			"type": "event_msg",
			"payload": map[string]any{
				"type": "item_completed",
				"item": map[string]any{
					"type":    "FileChange",
					"changes": map[string]any{filepath.Join(worktree, "main.go"): map[string]any{"type": "update"}},
				},
			},
		}),
	)
	got, err = src.Discover(context.Background())
	if err != nil || len(got) != 1 {
		t.Fatalf("discover: %v %+v", err, got)
	}
	if !sameDirectory(got[0].Cwd, worktree) {
		t.Fatalf("FileChange worktree cwd = %q, want %q", got[0].Cwd, worktree)
	}
}

func TestAntigravitySiblingWorktreeIgnoresArtifactsAndOutOfRepoFiles(t *testing.T) {
	repo, worktree := makeGitRepoWithWorktree(t)
	outside := t.TempDir()
	transcript := filepath.Join(t.TempDir(), "transcript_full.jsonl")

	rec := func(v any) string {
		b, _ := json.Marshal(v)
		return string(b)
	}
	body := rec(map[string]any{
		"step_index": 1, "type": "PLANNER_RESPONSE",
		"tool_calls": []any{
			map[string]any{"name": "edit_file", "args": map[string]any{"Path": filepath.Join(worktree, "main.go")}},
		},
	}) + "\n" + rec(map[string]any{
		"step_index": 2, "type": "PLANNER_RESPONSE",
		"tool_calls": []any{
			// Writing an artifact or file outside the repo must NOT clear the active worktree.
			map[string]any{"name": "write_file", "args": map[string]any{
				"Path":             filepath.Join(outside, "plan.md"),
				"ArtifactMetadata": map[string]any{"Summary": "plan"},
			}},
			map[string]any{"name": "write_file", "args": map[string]any{
				"Path": filepath.Join(outside, "scratch.txt"),
			}},
		},
	}) + "\n"
	if err := os.WriteFile(transcript, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}

	got := antigravityTranscriptWorktreeCwd(transcript, repo)
	if !sameDirectory(got, worktree) {
		t.Fatalf("antigravity worktree cwd = %q, want %q", got, worktree)
	}
}

func TestExtractWorktreeShellPath(t *testing.T) {
	base := "/Users/me/code/repo"
	cases := []struct {
		cmd  string
		want string
	}{
		{"git worktree add -b feat ../repo-feat main", "/Users/me/code/repo-feat"},
		{"git worktree add --detach /tmp/wt", "/tmp/wt"},
		{"cd ../repo-feat && go test ./...", "/Users/me/code/repo-feat"},
		{"git -C ../repo-feat commit -m hi", "/Users/me/code/repo-feat"},
		// Read-only git -C inspection should NOT switch cwd.
		{"git -C ../repo-other status", ""},
		{"git -C ../repo-other diff HEAD", ""},
		{"git -C ../repo-other log -n 5", ""},
	}
	for _, tc := range cases {
		if got := extractWorktreeShellPath(base, tc.cmd); got != tc.want {
			t.Errorf("extractWorktreeShellPath(%q) = %q, want %q", tc.cmd, got, tc.want)
		}
	}
}

func TestMessagesWorktreeCwd(t *testing.T) {
	repo, worktree := makeGitRepoWithWorktree(t)
	msgs := []protocol.Message{
		{Role: protocol.RoleTool, Tool: &protocol.Tool{Name: "Edit", Summary: filepath.Join(worktree, "main.go"), Status: protocol.ToolOK}},
	}
	if got := messagesWorktreeCwd(msgs, repo); !sameDirectory(got, worktree) {
		t.Fatalf("messagesWorktreeCwd = %q, want %q", got, worktree)
	}
}

func TestAntigravityWorktreeSurvivesLargeNeutralAppendsAndBaseCwdCommands(t *testing.T) {
	repo, worktree := makeGitRepoWithWorktree(t)
	transcript := filepath.Join(t.TempDir(), "transcript_full.jsonl")

	rec := func(v any) string {
		b, _ := json.Marshal(v)
		return string(b)
	}
	appendLines := func(lines ...string) {
		t.Helper()
		f, err := os.OpenFile(transcript, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
		if err != nil {
			t.Fatal(err)
		}
		for _, l := range lines {
			if _, err := f.WriteString(l + "\n"); err != nil {
				f.Close()
				t.Fatal(err)
			}
		}
		f.Close()
		future := time.Now().Add(2 * time.Second)
		_ = os.Chtimes(transcript, future, future)
	}

	// 1. Agent edits a file inside sibling worktree.
	appendLines(rec(map[string]any{
		"step_index": 1, "type": "PLANNER_RESPONSE",
		"tool_calls": []any{
			map[string]any{"name": "edit_file", "args": map[string]any{"Path": filepath.Join(worktree, "main.go")}},
		},
	}))

	cache := newCwdCache()
	if got := cache.lookup(transcript, repo, antigravityTranscriptWorktreeCwdRange); !sameDirectory(got, worktree) {
		t.Fatalf("initial worktree = %q, want %q", got, worktree)
	}

	// 2. Append > 512KB of neutral read_file / tool results + a neutral run_command
	// whose default Cwd is repo (main checkout). Neither may flip the session back to main.
	blob := strings.Repeat("x", 32*1024)
	for i := 0; i < 18; i++ {
		appendLines(
			rec(map[string]any{
				"step_index": 2 + i*2, "type": "PLANNER_RESPONSE",
				"tool_calls": []any{
					map[string]any{"name": "read_file", "args": map[string]any{"Path": filepath.Join(worktree, "main.go")}},
					map[string]any{"name": "run_command", "args": map[string]any{"CommandLine": "go test ./...", "Cwd": repo}},
				},
			}),
			rec(map[string]any{"step_index": 3 + i*2, "type": "GENERIC", "content": blob}),
		)
	}

	// Warm cache (incremental scan) keeps the sibling worktree.
	if got := cache.lookup(transcript, repo, antigravityTranscriptWorktreeCwdRange); !sameDirectory(got, worktree) {
		t.Fatalf("warm cache after >512KB neutral appends = %q, want %q", got, worktree)
	}

	// Cold cache (daemon restart) walks backwards across chunks and finds the sibling worktree.
	cold := newCwdCache()
	if got := cold.lookup(transcript, repo, antigravityTranscriptWorktreeCwdRange); !sameDirectory(got, worktree) {
		t.Fatalf("cold cache after >512KB neutral appends = %q, want %q", got, worktree)
	}

	// 3. Explicit edit back in main checkout cleanly returns to repo ("").
	appendLines(rec(map[string]any{
		"step_index": 99, "type": "PLANNER_RESPONSE",
		"tool_calls": []any{
			map[string]any{"name": "edit_file", "args": map[string]any{"Path": filepath.Join(repo, "main.go")}},
		},
	}))
	if got := cache.lookup(transcript, repo, antigravityTranscriptWorktreeCwdRange); got != "" {
		t.Fatalf("after main edit = %q, want empty (revert to base)", got)
	}
}

func TestClaudeAndCodexWorktreesSurviveNeutralTurnsAndDefaultCwdCommands(t *testing.T) {
	repo, worktree := makeGitRepoWithWorktree(t)
	rec := func(v any) string {
		b, _ := json.Marshal(v)
		return string(b)
	}

	// Claude: sibling Edit followed by >512KB of neutral Read turns still carrying cwd=repo.
	claudeTranscript := filepath.Join(t.TempDir(), "claude.jsonl")
	var claudeBuf strings.Builder
	claudeBuf.WriteString(rec(map[string]any{
		"type": "assistant", "cwd": repo, "isSidechain": false,
		"message": map[string]any{
			"role": "assistant",
			"content": []any{
				map[string]any{"type": "tool_use", "id": "t1", "name": "Edit", "input": map[string]any{"file_path": filepath.Join(worktree, "main.go")}},
			},
		},
	}) + "\n")
	if err := os.WriteFile(claudeTranscript, []byte(claudeBuf.String()), 0o600); err != nil {
		t.Fatal(err)
	}

	cache := newCwdCache()
	if got := cache.lookup(claudeTranscript, repo, claudeTranscriptLiveCwdRange); !sameDirectory(got, worktree) {
		t.Fatalf("claude initial = %q, want %q", got, worktree)
	}
	f, err := os.OpenFile(claudeTranscript, os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		t.Fatal(err)
	}
	pad := strings.Repeat("a", 32*1024)
	for i := 0; i < 16; i++ {
		_, _ = f.WriteString(rec(map[string]any{"type": "user", "cwd": repo, "isSidechain": false, "text": pad}) + "\n")
	}
	f.Close()
	if got := cache.lookup(claudeTranscript, repo, claudeTranscriptLiveCwdRange); !sameDirectory(got, worktree) {
		t.Fatalf("claude warm after >512KB neutral turns = %q, want %q", got, worktree)
	}
	if got := newCwdCache().lookup(claudeTranscript, repo, claudeTranscriptLiveCwdRange); !sameDirectory(got, worktree) {
		t.Fatalf("claude cold after >512KB neutral turns = %q, want %q", got, worktree)
	}

	// Codex: FileChange in worktree followed by CommandExecution with default cwd=repo.
	codexTranscript := filepath.Join(t.TempDir(), "codex.jsonl")
	lines := strings.Join([]string{
		rec(map[string]any{"type": "turn_context", "payload": map[string]any{"cwd": repo}}),
		rec(map[string]any{
			"type": "event_msg",
			"payload": map[string]any{
				"type": "item_completed",
				"item": map[string]any{
					"type":    "FileChange",
					"changes": map[string]any{filepath.Join(worktree, "main.go"): map[string]any{"type": "update"}},
				},
			},
		}),
		rec(map[string]any{
			"type": "event_msg",
			"payload": map[string]any{
				"type": "item_completed",
				"item": map[string]any{
					"type":    "CommandExecution",
					"cwd":     repo,
					"command": []string{"/bin/zsh", "-lc", "go test ./..."},
				},
			},
		}),
	}, "\n") + "\n"
	if err := os.WriteFile(codexTranscript, []byte(lines), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := codexTranscriptLiveCwd(codexTranscript, repo); !sameDirectory(got, worktree) {
		t.Fatalf("codex after default-cwd command = %q, want %q", got, worktree)
	}
}
