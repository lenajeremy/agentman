package tmux

import (
	"fmt"
	"os"
	"strings"
	"unicode/utf8"
)

// maxCommandBytes is the longest command given to tmux as it is.
//
// tmux hands a command to its server as one message of at most 16 KB, and
// refuses a longer one with "command too long". A thread carried over to
// another agent alone is that long, and a message may be four times it. The
// limit here leaves room for the names and flags around the text.
const maxCommandBytes = 12 * 1024

// commandBytes is how much of tmux's limit args take: each one, and the zero
// byte that ends it.
func commandBytes(args []string) int {
	total := 0
	for _, arg := range args {
		total += len(arg) + 1
	}
	return total
}

// shorten returns env and command as tmux can take them alongside the base
// bytes the rest of the tmux command needs. When they are too long, the
// command becomes a script that runs it, which holds env too if that alone is
// too long. script is its path, "" when there is none: it deletes itself as
// it starts, and is the caller's to delete if it never does.
func shorten(base int, env, command []string) (shortEnv, shortCommand []string, script string, err error) {
	// Each variable is passed with a "-e" of its own.
	envBytes := commandBytes(env) + 3*len(env)
	if base+envBytes+commandBytes(command) <= maxCommandBytes {
		return env, command, "", nil
	}
	if base+envBytes > maxCommandBytes/2 {
		command = append(append([]string{"/usr/bin/env"}, env...), command...)
		env = nil
	}
	script, err = writeLaunchScript(command)
	if err != nil {
		return nil, nil, "", err
	}
	return env, []string{"/bin/sh", script}, script, nil
}

// writeLaunchScript writes a shell script that deletes itself and becomes
// command, and returns its path.
//
// exec keeps the process: the agent has the pane's own pid and exactly the
// arguments it would have had from tmux, which is what discovery matches on.
// Only the user can read the file, as it holds what they wrote.
func writeLaunchScript(command []string) (string, error) {
	file, err := os.CreateTemp("", "agentman-launch-*")
	if err != nil {
		return "", err
	}
	var script strings.Builder
	script.WriteString("/bin/rm -f " + shellQuote(file.Name()) + "\nexec")
	for _, arg := range command {
		script.WriteString(" " + shellQuote(arg))
	}
	script.WriteString("\n")
	_, err = file.WriteString(script.String())
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		_ = os.Remove(file.Name())
		return "", fmt.Errorf("could not write the command down: %w", err)
	}
	return file.Name(), nil
}

// shellQuote makes text one word a shell reads exactly as it is.
func shellQuote(text string) string {
	return "'" + strings.ReplaceAll(text, "'", `'\''`) + "'"
}

// pieces cuts text into parts tmux can type one after the other, never
// through the middle of a character.
func pieces(text string) []string {
	var parts []string
	for len(text) > maxCommandBytes {
		cut := maxCommandBytes
		for cut > maxCommandBytes-utf8.UTFMax && !utf8.RuneStart(text[cut]) {
			cut--
		}
		parts = append(parts, text[:cut])
		text = text[cut:]
	}
	return append(parts, text)
}
