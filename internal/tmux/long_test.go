package tmux

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"unicode/utf8"
)

// longText is awkward on purpose: quotes, shell syntax, blank lines, accents
// and an ending newline all have to arrive as they are.
func longText(size int) string {
	line := "it's \"quoted\" $HOME `date` \\n $(rm -rf x) é 日本 🙂\n\n\t- 'a' && b; c | d\n"
	return strings.Repeat(line, size/len(line)+1) + "the end\n"
}

// newRecorder is a program that writes down its arguments, one file each, its
// environment and its pid.
func newRecorder(t *testing.T) (program, dir string) {
	t.Helper()
	dir = t.TempDir()
	program = filepath.Join(dir, "agent")
	script := "#!/bin/sh\ncd '" + dir + "'\ni=0\nfor a in \"$@\"; do i=$((i+1)); printf '%s' \"$a\" > arg$i; done\n" +
		"env > env.txt\necho $$ > pid\necho $# > count.tmp\nmv count.tmp count\nsleep 30\n"
	if err := os.WriteFile(program, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}
	return program, dir
}

func launchScripts(t *testing.T) []string {
	t.Helper()
	found, err := filepath.Glob(filepath.Join(os.TempDir(), "agentman-launch-*"))
	if err != nil {
		t.Fatal(err)
	}
	return found
}

func TestLaunchTakesACommandLongerThanTmuxDoes(t *testing.T) {
	requireTmux(t)
	for _, size := range []int{100, maxCommandBytes - 200, maxCommandBytes, 16 * 1024, 64 * 1024} {
		t.Setenv("TMPDIR", t.TempDir())
		program, dir := newRecorder(t)
		prompt := longText(size)
		name := NewName("test")
		if err := Launch(context.Background(), name, dir, []string{program, "--session-id", "abc", "--", prompt}, "GREETING=it's me"); err != nil {
			t.Fatalf("%d bytes: %v", size, err)
		}
		t.Cleanup(func() { _ = Kill(context.Background(), name) })
		readSoon(t, filepath.Join(dir, "count"), "4")

		for file, want := range map[string]string{"arg1": "--session-id", "arg2": "abc", "arg3": "--", "arg4": prompt} {
			if got, err := os.ReadFile(filepath.Join(dir, file)); err != nil || string(got) != want {
				t.Errorf("%d bytes: %s arrived changed (%d bytes, wanted %d, %v)", size, file, len(got), len(want), err)
			}
		}
		if env := readSoon(t, filepath.Join(dir, "env.txt"), "GREETING="); !strings.Contains(env, "GREETING=it's me\n") {
			t.Errorf("%d bytes: the environment was lost", size)
		}
		// Discovery matches an agent by its pane's pid.
		pid := strings.TrimSpace(readSoon(t, filepath.Join(dir, "pid"), "\n"))
		if pane, err := run(context.Background(), "display-message", "-p", "-t", name, "#{pane_pid}"); err != nil || strings.TrimSpace(pane) != pid {
			t.Errorf("%d bytes: the pane's pid is %s and the agent's %s (%v)", size, strings.TrimSpace(pane), pid, err)
		}
		if left := launchScripts(t); len(left) != 0 {
			t.Errorf("%d bytes: left what the user wrote behind in %v", size, left)
		}
	}
}

func TestLaunchTakesAnEnvironmentLongerThanTmuxDoes(t *testing.T) {
	requireTmux(t)
	t.Setenv("TMPDIR", t.TempDir())
	program, dir := newRecorder(t)
	name := NewName("test")
	long := strings.Repeat("/nix/store/it's-a-path:", 1000)
	if err := Launch(context.Background(), name, dir, []string{program, "hello"}, "LONG_PATH="+long, "SHORT=yes"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = Kill(context.Background(), name) })
	readSoon(t, filepath.Join(dir, "count"), "1")
	env := readSoon(t, filepath.Join(dir, "env.txt"), "SHORT=")
	if !strings.Contains(env, "LONG_PATH="+long+"\n") || !strings.Contains(env, "SHORT=yes\n") {
		t.Errorf("the environment didn't arrive whole: %d bytes", len(env))
	}
	if got, _ := os.ReadFile(filepath.Join(dir, "arg1")); string(got) != "hello" {
		t.Errorf("the argument arrived as %q", got)
	}
}

func TestAFailedLongLaunchLeavesNoScriptBehind(t *testing.T) {
	requireTmux(t)
	name, _ := newSink(t)
	t.Setenv("TMPDIR", t.TempDir())
	// A session of that name is already running, so tmux refuses this one.
	if err := Launch(context.Background(), name, t.TempDir(), []string{"/bin/echo", longText(20_000)}); err == nil {
		t.Fatal("a second session of the same name unexpectedly started")
	}
	if left := launchScripts(t); len(left) != 0 {
		t.Errorf("left what the user wrote behind in %v", left)
	}
}

func TestSendTakesALineLongerThanTmuxDoes(t *testing.T) {
	requireTmux(t)
	for _, size := range []int{maxCommandBytes, 16 * 1024, 60 * 1024} {
		staged := filepath.Join(t.TempDir(), "raw")
		// cat behind a terminal in line mode keeps only 1 KB of a line, so the
		// pane reads it raw.
		raw := NewName("test")
		if err := Launch(context.Background(), raw, "", []string{"/bin/sh", "-c", "stty raw -echo; echo ready; cat > '" + staged + "'"}); err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = Kill(context.Background(), raw) })
		waitFor(t, func() bool { _, err := os.Stat(staged); return err == nil }, "the pane did not start")

		message := strings.Repeat("a long line é ", size/15+1) + "THE END"
		if err := Send(context.Background(), raw, message); err != nil {
			t.Fatalf("%d bytes: %v", size, err)
		}
		if got := readSoon(t, staged, "THE END"); !strings.Contains(got, message) {
			t.Errorf("%d bytes arrived as %d", len(message), len(got))
		}
	}
}

func TestATypedAnswerCanBeLongerThanTmuxTakes(t *testing.T) {
	requireTmux(t)
	staged := filepath.Join(t.TempDir(), "raw")
	name := NewName("test")
	if err := Launch(context.Background(), name, "", []string{"/bin/sh", "-c", "stty raw -echo; cat > '" + staged + "'"}); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = Kill(context.Background(), name) })
	waitFor(t, func() bool { _, err := os.Stat(staged); return err == nil }, "the pane did not start")

	answer := strings.Repeat("日本🙂é ", 3000) + "THE END"
	if err := typeAnswerText(context.Background(), name, answer); err != nil {
		t.Fatal(err)
	}
	if got := readSoon(t, staged, "THE END"); got != answer {
		t.Errorf("%d bytes arrived as %d", len(answer), len(got))
	}
}

func TestPiecesKeepCharactersWhole(t *testing.T) {
	for _, text := range []string{"", "short", strings.Repeat("🙂", 10_000), "x" + strings.Repeat("🙂", 10_000), strings.Repeat("é", 20_000), strings.Repeat("a", maxCommandBytes), strings.Repeat("\x80", 30_000)} {
		parts := pieces(text)
		if strings.Join(parts, "") != text {
			t.Errorf("%d bytes came back changed", len(text))
		}
		for _, part := range parts {
			if len(part) > maxCommandBytes || utf8.ValidString(text) && !utf8.ValidString(part) {
				t.Errorf("a piece of %d bytes is too long or cuts a character", len(part))
			}
		}
	}
}
