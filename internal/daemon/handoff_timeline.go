package daemon

import (
	"context"
	"fmt"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// The one timeline of a thread several agents have had in turn. Each agent's
// part (a segment) is paged by its own adapter, newest first, so a page of
// the latest messages reads only the end of the active agent's transcript,
// however long the thread is. The agents' checks read such a page of every
// session each minute.

// handoffPosition is how far back in a thread a page has read: to a place in
// one segment, by its adapter's own cursor, which is empty at its end.
type handoffPosition struct {
	segment int
	// ceiling is the time of the earliest message already given, which
	// everything before it is kept under; 0 when nothing has been.
	ceiling int64
	// whole is set when the segment has been read to its start: the divider
	// comes next.
	whole  bool
	native string
}

func (p handoffPosition) cursor() string {
	return fmt.Sprintf("%s%d:%d:%t:%s", handoffCursorPref, p.segment, p.ceiling, p.whole, p.native)
}

func parseHandoffPosition(cursor string, segments int) (handoffPosition, bool) {
	rest, ok := strings.CutPrefix(cursor, handoffCursorPref)
	parts := strings.SplitN(rest, ":", 4)
	if !ok || len(parts) != 4 {
		return handoffPosition{}, false
	}
	segment, err := strconv.Atoi(parts[0])
	if err != nil || segment < 0 || segment >= segments {
		return handoffPosition{}, false
	}
	ceiling, err := strconv.ParseInt(parts[1], 10, 64)
	if err != nil {
		return handoffPosition{}, false
	}
	return handoffPosition{segment: segment, ceiling: ceiling, whole: parts[2] == "true", native: parts[3]}, true
}

// handoffPart is some of a segment's messages, oldest first.
type handoffPart struct {
	messages []protocol.Message
	// earlier is the adapter's cursor to what is before them, and whole is
	// set when nothing is: they reach the segment's start.
	earlier string
	whole   bool
}

// fetchStitchedMessages returns a page of the unified timeline across all
// provider segments of an in-place handed-off thread, with a NoticeHandoff
// divider at each boundary. Returns handled=false for ordinary single-provider
// sessions so they follow the direct registry path with zero overhead.
//
// The active (last) segment keeps its own IDs and timestamps, so live Follow
// messages match it; what came before is kept earlier than it.
func (d *Daemon) fetchStitchedMessages(ctx context.Context, sessionID, before string, limit int) (protocol.Page, bool, error) {
	thread := d.links.handoffThreadFor(sessionID)
	if thread == nil || len(thread.Segments) <= 1 {
		return protocol.Page{}, false, nil
	}
	last := len(thread.Segments) - 1
	position := handoffPosition{segment: last}
	if before != "" {
		var ok bool
		if position, ok = parseHandoffPosition(before, len(thread.Segments)); !ok {
			// Unknown cursor format: no older items.
			return protocol.NewPage(sessionID, nil, "", false), true, nil
		}
	}

	var found []protocol.Message // newest first
	var ready *handoffPart       // read already, to place the divider after it
	for reads := 0; len(found) < limit && reads < handoffMaxPages; reads++ {
		if position.whole {
			if position.segment == 0 {
				break
			}
			earlier := d.readHandoffPart(ctx, thread, position.segment-1, "", max(limit-len(found)-1, 1))
			divider := handoffDivider(thread, position, earlier.messages, sessionID)
			if position.segment == last {
				d.setHandoffFloor(sessionID, divider.Ts)
			}
			found = append(found, divider)
			position = handoffPosition{segment: position.segment - 1, ceiling: divider.Ts}
			ready = &earlier
			continue
		}
		part := ready
		if part == nil {
			read := d.readHandoffPart(ctx, thread, position.segment, position.native, limit-len(found))
			part = &read
		}
		ready = nil
		for _, message := range slices.Backward(part.messages) {
			found = append(found, position.place(message, sessionID, position.segment == last))
		}
		position.native, position.whole = part.earlier, part.whole
	}
	// A page cut short by a cancelled read would look like the thread's start.
	if err := ctx.Err(); err != nil {
		return protocol.Page{}, true, err
	}

	slices.Reverse(found)
	if position.segment == 0 && position.whole {
		return protocol.NewPage(sessionID, found, "", false), true, nil
	}
	return protocol.NewPage(sessionID, found, position.cursor(), true), true, nil
}

// place is a message as the thread shows it, and lowers the ceiling to it. A
// frozen segment's IDs say which segment they are of, since a provider
// switched back to carries on in the same session.
func (p *handoffPosition) place(message protocol.Message, sessionID string, active bool) protocol.Message {
	message.SessionID = sessionID
	if !active {
		message.ID = fmt.Sprintf("hseg:%d:%s", p.segment, message.ID)
		if p.ceiling > 0 && message.Ts >= p.ceiling {
			message.Ts = p.ceiling - 1
		}
	}
	if message.Ts > 0 {
		p.ceiling = message.Ts
	}
	return message
}

// handoffDivider is the switch to the segment at position, whose messages
// start at its ceiling. It goes right after the outgoing agent's last message,
// so it stays where it is when the new provider writes its first one, even a
// provider that records whole seconds; or right before that first one, when
// the clocks disagree.
func handoffDivider(thread *handoffThread, position handoffPosition, outgoing []protocol.Message, sessionID string) protocol.Message {
	from, to := thread.Segments[position.segment-1], thread.Segments[position.segment]
	at := to.StartedAt
	if at == 0 {
		at = time.Now().UnixMilli()
	}
	if len(outgoing) > 0 && outgoing[len(outgoing)-1].Ts > 0 {
		at = outgoing[len(outgoing)-1].Ts + 1
	}
	if position.ceiling > 0 && at >= position.ceiling {
		at = position.ceiling - 1
	}
	return protocol.Message{
		ID:        fmt.Sprintf("handoff-div:%s:%d", thread.ThreadID, position.segment),
		SessionID: sessionID,
		Role:      protocol.RoleSystem,
		Ts:        at,
		Text:      handoffDividerText(from.Kind, to.Kind, to.Model, to.Mode),
		Notice:    protocol.NoticeHandoff,
		Handoff: &protocol.HandoffNotice{
			FromKind: from.Kind,
			ToKind:   to.Kind,
			ToModel:  to.Model,
			Mode:     to.Mode,
		},
	}
}

// readHandoffPart reads about want of a segment's messages before cursor, or
// its last ones without a cursor: as many as its adapter gives, and up to a
// full page where the segment closed further back. One that can't be read is
// empty: the rest of the thread still shows.
func (d *Daemon) readHandoffPart(ctx context.Context, thread *handoffThread, index int, cursor string, want int) handoffPart {
	segment := thread.Segments[index]
	page, id := d.handoffPage(ctx, segment, cursor, want)
	// A segment is closed at the last message its agent had then. The agent
	// may have written more since, and has when the thread came back to it:
	// that message can then be any distance back.
	if closing := segment.ToMessageID; closing != "" && cursor == "" {
		newest, look := page, handoffMaxPages
		if slices.ContainsFunc(thread.Segments[index+1:], segment.sameSession) {
			look = handoffClosingPages
		}
		for reads := 1; ; reads++ {
			if at := messageIndex(page.Messages, closing); at >= 0 {
				page.Messages = page.Messages[:at+1]
				break
			}
			if !page.HasMore || page.NextCursor == "" || reads >= look || ctx.Err() != nil {
				page = newest // not there any more: all the agent has
				break
			}
			older, err := d.registry.Page(ctx, id, page.NextCursor, maxPageMessages)
			if err != nil || older.NextCursor == page.NextCursor {
				page = newest
				break
			}
			page = older
		}
	}
	if from := segment.FromMessageID; from != "" {
		if at := messageIndex(page.Messages, from); at >= 0 {
			return handoffPart{messages: page.Messages[at+1:], whole: true}
		}
	}
	whole := !page.HasMore || page.NextCursor == "" || page.NextCursor == cursor
	return handoffPart{messages: page.Messages, earlier: page.NextCursor, whole: whole}
}

// handoffPage is one page of the session a segment is of, and the ID that
// found it: the pane's, or the conversation's own once the pane is gone.
func (d *Daemon) handoffPage(ctx context.Context, segment handoffSegment, cursor string, want int) (protocol.Page, string) {
	ids := []string{segment.SessionID}
	if segment.NativeKey != "" && segment.NativeKey != segment.SessionID {
		ids = append(ids, segment.NativeKey)
	}
	for _, id := range ids {
		page, err := d.registry.Page(ctx, id, cursor, want)
		if err != nil && d.reopenFromSearch(ctx, id) {
			page, err = d.registry.Page(ctx, id, cursor, want)
		}
		if err == nil && (len(page.Messages) > 0 || page.HasMore) {
			return page, id
		}
	}
	return protocol.Page{}, segment.SessionID
}

// sameSession reports whether two segments are of one conversation.
func (s handoffSegment) sameSession(other handoffSegment) bool {
	return s.SessionID == other.SessionID || (s.NativeKey != "" && s.NativeKey == other.NativeKey)
}

func messageIndex(messages []protocol.Message, id string) int {
	return slices.IndexFunc(messages, func(message protocol.Message) bool { return message.ID == id })
}
