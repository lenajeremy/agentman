package daemon

import (
	"context"
	"fmt"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

func timelineMessages(session, prefix string, from, count int, at int64) []protocol.Message {
	var messages []protocol.Message
	for i := range count {
		messages = append(messages, protocol.Message{
			ID: fmt.Sprintf("%s%d", prefix, from+i), SessionID: session, Role: protocol.RoleAssistant, Ts: at + int64(i), Text: "said",
		})
	}
	return messages
}

// timelineDaemon is a daemon whose one thread went from Claude to Cursor and
// back to the same Claude conversation, with the given messages in each part.
func timelineDaemon(t *testing.T, first, second, third int) (*Daemon, *mentionTestSource, *mentionTestSource, *handoffThread) {
	t.Helper()
	claude := &mentionTestSource{kind: protocol.KindClaude, messages: map[string][]protocol.Message{
		"claude:a": append(timelineMessages("claude:a", "a", 0, first, 1_000), timelineMessages("claude:a", "a", first, third, 30_000)...),
	}}
	cursor := &mentionTestSource{kind: protocol.KindCursorCLI, messages: map[string][]protocol.Message{
		"cursor-cli:b": timelineMessages("cursor-cli:b", "b", 0, second, 20_000),
	}}
	reg := source.NewRegistry()
	reg.Add(claude)
	reg.Add(cursor)
	d := New(reg, &recordingSink{})
	d.SetLinksFile(filepath.Join(t.TempDir(), "links.json"))
	thread := &handoffThread{ThreadID: "claude:a", ActiveSessionID: "claude:a", Segments: []handoffSegment{
		{SessionID: "claude:a", Kind: protocol.KindClaude, StartedAt: 1_000, ToMessageID: fmt.Sprintf("a%d", first-1)},
		{SessionID: "cursor-cli:b", Kind: protocol.KindCursorCLI, StartedAt: 19_999, ToMessageID: fmt.Sprintf("b%d", second-1), Mode: "full"},
		{SessionID: "claude:a", Kind: protocol.KindClaude, StartedAt: 29_999, FromMessageID: fmt.Sprintf("a%d", first-1), Mode: "delta"},
	}}
	useThread(d, thread)
	return d, claude, cursor, thread
}

func useThread(d *Daemon, thread *handoffThread) {
	d.links.mu.Lock()
	defer d.links.mu.Unlock()
	d.links.handoffs = map[string]*handoffThread{thread.ThreadID: thread}
	d.links.sessionToThread = map[string]string{"claude:a": thread.ThreadID}
}

func timelinePage(t *testing.T, d *Daemon, before string, limit int) protocol.Page {
	t.Helper()
	page, handled, err := d.fetchStitchedMessages(context.Background(), "claude:a", before, limit)
	if err != nil || !handled {
		t.Fatalf("handled %v, %v", handled, err)
	}
	return page
}

// wholeTimeline scrolls from the newest message to the first.
func wholeTimeline(t *testing.T, d *Daemon, limit int) []protocol.Message {
	t.Helper()
	var all []protocol.Message
	before := ""
	for range 5_000 {
		page := timelinePage(t, d, before, limit)
		// Where a segment closed, a page has what its adapter's did.
		if len(page.Messages) > limit+maxPageMessages {
			t.Fatalf("a page of %d has %d messages", limit, len(page.Messages))
		}
		all = append(append([]protocol.Message(nil), page.Messages...), all...)
		if !page.HasMore {
			return all
		}
		before = page.NextCursor
	}
	t.Fatal("never reached the start")
	return nil
}

func timelineIDs(messages []protocol.Message) []string {
	ids := []string{}
	for _, message := range messages {
		ids = append(ids, message.ID)
	}
	return ids
}

func wantTimeline(first, second, third int) []string {
	want := []string{}
	for i := range first {
		want = append(want, fmt.Sprintf("hseg:0:a%d", i))
	}
	want = append(want, "handoff-div:claude:a:1")
	for i := range second {
		want = append(want, fmt.Sprintf("hseg:1:b%d", i))
	}
	want = append(want, "handoff-div:claude:a:2")
	for i := range third {
		want = append(want, fmt.Sprintf("a%d", first+i))
	}
	return want
}

// The agents' checks ask for the latest messages of every session each
// minute: a long thread must not be read through for it.
func TestTheLatestPageOfAHandedOffThreadReadsOnlyItsEnd(t *testing.T) {
	d, claude, cursor, _ := timelineDaemon(t, 900, 900, 900)
	page := timelinePage(t, d, "", 40)
	if len(page.Messages) != 40 || page.Messages[39].ID != "a1799" || page.Messages[0].ID != "a1760" || !page.HasMore {
		t.Fatalf("page = %v, more %v", timelineIDs(page.Messages), page.HasMore)
	}
	if len(claude.pages) != 1 || len(cursor.pages) != 0 {
		t.Fatalf("read %d pages of claude and %d of cursor, want 1 and 0", len(claude.pages), len(cursor.pages))
	}
}

func TestScrollingAHandedOffThreadShowsEachMessageOnce(t *testing.T) {
	for _, size := range [][3]int{{1, 1, 1}, {2, 3, 2}, {40, 40, 40}, {39, 41, 40}, {41, 1, 39}, {700, 650, 720}} {
		for _, limit := range []int{1, 2, 7, 40} {
			d, _, _, _ := timelineDaemon(t, size[0], size[1], size[2])
			all := wholeTimeline(t, d, limit)
			if got, want := timelineIDs(all), wantTimeline(size[0], size[1], size[2]); !slices.Equal(got, want) {
				t.Fatalf("%v by %d: %d messages, want %d\n%v", size, limit, len(got), len(want), got[:min(len(got), 60)])
			}
			for i := 1; i < len(all); i++ {
				if all[i].Ts <= all[i-1].Ts {
					t.Fatalf("%v by %d: %s at %d is not after %s at %d", size, limit, all[i].ID, all[i].Ts, all[i-1].ID, all[i-1].Ts)
				}
			}
		}
	}
}

// An agent that records whole seconds can date its first message before the
// last one of the agent it took over from.
func TestAHandedOffThreadStaysInOrderWhenClocksDisagree(t *testing.T) {
	for _, limit := range []int{1, 3, 40} {
		d, claude, cursor, _ := timelineDaemon(t, 50, 50, 50)
		for i := range cursor.messages["cursor-cli:b"] {
			cursor.messages["cursor-cli:b"][i].Ts = 1_020 + int64(i) // during Claude's
		}
		for i := 50; i < 100; i++ {
			claude.messages["claude:a"][i].Ts = 1_030 + int64(i)
		}
		all := wholeTimeline(t, d, limit)
		if got := timelineIDs(all); !slices.Equal(got, wantTimeline(50, 50, 50)) {
			t.Fatalf("by %d: %v", limit, got)
		}
		for i := 1; i < len(all); i++ {
			if all[i].Ts <= all[i-1].Ts {
				t.Fatalf("by %d: %s at %d is not after %s at %d", limit, all[i].ID, all[i].Ts, all[i-1].ID, all[i-1].Ts)
			}
		}
		if last := all[len(all)-1]; last.Ts != 1_129 {
			t.Fatalf("the active agent's own time changed to %d", last.Ts)
		}
	}
}

func TestAHandedOffThreadShowsWhatItCanRead(t *testing.T) {
	t.Run("nothing from the new agent yet", func(t *testing.T) {
		d, _, _, _ := timelineDaemon(t, 3, 2, 0)
		if got := timelineIDs(timelinePage(t, d, "", 40).Messages); !slices.Equal(got, wantTimeline(3, 2, 0)) {
			t.Fatalf("%v", got)
		}
	})
	t.Run("an earlier agent's conversation is gone", func(t *testing.T) {
		d, _, cursor, _ := timelineDaemon(t, 3, 2, 2)
		delete(cursor.messages, "cursor-cli:b")
		if got := timelineIDs(wholeTimeline(t, d, 2)); !slices.Equal(got, wantTimeline(3, 0, 2)) {
			t.Fatalf("%v", got)
		}
	})
	t.Run("the message it closed at is gone", func(t *testing.T) {
		d, _, _, thread := timelineDaemon(t, 3, 5, 2)
		thread.Segments[1].ToMessageID = "gone"
		useThread(d, thread)
		if got := timelineIDs(wholeTimeline(t, d, 4)); !slices.Equal(got, wantTimeline(3, 5, 2)) {
			t.Fatalf("%v", got)
		}
	})
	t.Run("an earlier agent wrote more since", func(t *testing.T) {
		d, _, cursor, _ := timelineDaemon(t, 3, 5, 2)
		cursor.messages["cursor-cli:b"] = append(cursor.messages["cursor-cli:b"], timelineMessages("cursor-cli:b", "later", 0, 60, 40_000)...)
		if got := timelineIDs(wholeTimeline(t, d, 4)); !slices.Equal(got, wantTimeline(3, 5, 2)) {
			t.Fatalf("%v", got)
		}
	})
	t.Run("a pane that is gone reads by its conversation", func(t *testing.T) {
		d, _, _, thread := timelineDaemon(t, 3, 5, 2)
		thread.Segments[1].SessionID, thread.Segments[1].NativeKey = "cursor-cli:pane", "cursor-cli:b"
		useThread(d, thread)
		if got := timelineIDs(wholeTimeline(t, d, 4)); !slices.Equal(got, wantTimeline(3, 5, 2)) {
			t.Fatalf("%v", got)
		}
	})
	t.Run("a cursor it can't read", func(t *testing.T) {
		d, _, _, _ := timelineDaemon(t, 3, 5, 2)
		for _, cursor := range []string{"hcur:4", "nonsense", "hpos:", "hpos:9:1:false:", "hpos:-1:1:false:", "hpos:1:x:false:", "hpos:1:2:false"} {
			if page := timelinePage(t, d, cursor, 40); len(page.Messages) != 0 || page.HasMore || page.Messages == nil {
				t.Fatalf("%q gave %+v", cursor, page)
			}
		}
	})
	t.Run("a read that was called off", func(t *testing.T) {
		d, _, _, _ := timelineDaemon(t, 3, 5, 2)
		ctx, cancel := context.WithCancel(context.Background())
		cancel()
		if _, handled, err := d.fetchStitchedMessages(ctx, "claude:a", "", 40); !handled || err == nil {
			t.Fatalf("handled %v, %v", handled, err)
		}
	})
}

// An adapter's cursor is its own, colons and all.
func TestAHandoffCursorKeepsTheAdaptersOwn(t *testing.T) {
	for _, native := range []string{"", "812", "v2:msg:01:end", strings.Repeat("x", 400)} {
		for _, whole := range []bool{true, false} {
			want := handoffPosition{segment: 1, ceiling: 1_797_000_000_123, whole: whole, native: native}
			if got, ok := parseHandoffPosition(want.cursor(), 3); !ok || got != want {
				t.Fatalf("got %+v, want %+v", got, want)
			}
		}
	}
}
