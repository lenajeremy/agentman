package manager

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"github.com/anthropics/anthropic-sdk-go"
)

// What agy prints when its plan has no credits left, as agy 1.5.32 wrote it.
var agyOutOfCredits = []string{
	`{"event":"init","conversation_id":"7cf7e6ac-b2d7-4343-8661-be13fb4f3132","init":{"cwd":"/tmp/x"}}`,
	`{"event":"step_update","step_update":{"conversation_id":"7cf7e6ac-b2d7-4343-8661-be13fb4f3132","step_index":0,"state":"DONE","step_type":"user_input"}}`,
	`{"event":"step_update","step_update":{"conversation_id":"7cf7e6ac-b2d7-4343-8661-be13fb4f3132","step_index":1,"state":"DONE","step_type":"error_message"}}`,
	`{"event":"result","result":{"conversation_id":"7cf7e6ac-b2d7-4343-8661-be13fb4f3132","status":"ERROR","response":"","error":"Your AI credits balance is too low to continue.","duration_seconds":0,"num_turns":1}}`,
}

func sayHi() anthropic.BetaMessageNewParams {
	return anthropic.BetaMessageNewParams{
		Model:     anthropic.Model(defaultModel),
		MaxTokens: 100,
		Messages:  []anthropic.BetaMessageParam{anthropic.NewBetaUserMessage(anthropic.NewBetaTextBlock("hi"))},
	}
}

// agy saves a conversation for every run; Agentman deletes its own, and only
// one it can name, once what it cost is kept for Usage.
func TestAgyRunsLeaveNoConversationBehind(t *testing.T) {
	const id = "7cf7e6ac-b2d7-4343-8661-be13fb4f3132"
	for name, tc := range map[string]struct {
		lines []string
		err   error
		want  bool
		// keep is what keeping its usage does; nil is the usual success.
		keep AgyUsageKeeper
		// noKeeper is a daemon that has none to keep it with.
		noKeeper bool
	}{
		"answered":    {[]string{`{"event":"init","conversation_id":"` + id + `"}`, `{"event":"result","result":{"status":"SUCCESS","response":"ok"}}`}, nil, true, nil, false},
		"refused":     {agyOutOfCredits, nil, true, nil, false},
		"stopped":     {[]string{`{"event":"init","conversation_id":"` + id + `"}`}, context.Canceled, true, nil, false},
		"unnamed":     {[]string{`{"event":"result","result":{"status":"SUCCESS","response":"ok"}}`}, nil, false, nil, false},
		"a bad name":  {[]string{`{"event":"init","conversation_id":"--older-than"}`, `{"event":"result","result":{"status":"SUCCESS","response":"ok"}}`}, nil, false, nil, false},
		"a path":      {[]string{`{"event":"init","conversation_id":"../../../x"}`, `{"event":"result","result":{"status":"SUCCESS","response":"ok"}}`}, nil, false, nil, false},
		"an empty id": {[]string{`{"event":"init","conversation_id":""}`, `{"event":"result","result":{"status":"SUCCESS","response":"ok"}}`}, nil, false, nil, false},
		"not kept": {[]string{`{"event":"init","conversation_id":"` + id + `"}`, `{"event":"result","result":{"status":"SUCCESS","response":"ok"}}`}, nil, false,
			func(context.Context, ...string) ([]string, error) { return nil, errors.New("disk full") }, false},
		"kept something else": {[]string{`{"event":"init","conversation_id":"` + id + `"}`, `{"event":"result","result":{"status":"SUCCESS","response":"ok"}}`}, nil, false,
			func(context.Context, ...string) ([]string, error) { return nil, nil }, false},
		"nothing to keep with": {[]string{`{"event":"init","conversation_id":"` + id + `"}`, `{"event":"result","result":{"status":"SUCCESS","response":"ok"}}`}, nil, false, nil, true},
	} {
		t.Run(name, func(t *testing.T) {
			home := t.TempDir()
			brain := filepath.Join(home, ".gemini", "antigravity-cli", "brain")
			for _, dir := range []string{id, "someone-elses"} {
				if err := os.MkdirAll(filepath.Join(brain, dir, "scratch"), 0o755); err != nil {
					t.Fatal(err)
				}
			}
			var cleaned [][]string
			var kept []string
			keep := tc.keep
			if keep == nil && !tc.noKeeper {
				keep = func(ctx context.Context, ids ...string) ([]string, error) {
					if ctx.Err() != nil {
						t.Error("the keeping was cancelled with the run")
					}
					kept = append(kept, ids...)
					return ids, nil
				}
			}
			c := &cliModel{sub: subAgy, binary: "agy", home: home, keep: keep, run: func(ctx context.Context, _ string, args []string, _ string, _ []string, _ string, onLine func(string)) (string, error) {
				if args[0] == "conversations" {
					if ctx.Err() != nil {
						t.Error("the deleting was cancelled with the run")
					}
					cleaned = append(cleaned, args)
					return "", nil
				}
				for _, line := range tc.lines {
					onLine(line)
				}
				return "", tc.err
			}}
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			if tc.err != nil {
				cancel()
			}
			_, _ = c.Stream(ctx, sayHi(), nil)
			c.tidying.Wait()

			_, err := os.Stat(filepath.Join(brain, id))
			if !tc.want {
				if len(cleaned) != 0 || err != nil {
					t.Fatalf("cleaned %v, brain folder: %v; want both left alone", cleaned, err)
				}
				return
			}
			if !slices.Equal(kept, []string{id}) {
				t.Fatalf("kept %v, want %s", kept, id)
			}
			if len(cleaned) != 1 || !slices.Equal(cleaned[0], []string{"conversations", "clean", "--yes", id}) {
				t.Fatalf("cleaned %v, want %s alone", cleaned, id)
			}
			if !os.IsNotExist(err) {
				t.Fatalf("its brain folder stays: %v", err)
			}
			if _, err := os.Stat(filepath.Join(brain, "someone-elses")); err != nil {
				t.Fatalf("another conversation's folder went: %v", err)
			}
		})
	}
}

// agy's command, given no IDs, deletes every conversation: Agentman never
// runs it so, nor with anything but an ID.
func TestDeletingNoConversationsRunsNothing(t *testing.T) {
	ran := false
	c := &cliModel{sub: subAgy, binary: "agy", run: func(context.Context, string, []string, string, []string, string, func(string)) (string, error) {
		ran = true
		return "", nil
	}}
	if err := c.deleteAgy(context.Background(), "agy", nil); err != nil || ran {
		t.Fatalf("no IDs: ran %v, %v", ran, err)
	}
	if err := c.deleteAgy(context.Background(), "agy", []string{"7cf7e6ac-b2d7-4343-8661-be13fb4f3132", "--older-than"}); err == nil || ran {
		t.Fatalf("a flag among the IDs: ran %v, %v", ran, err)
	}
}
