package daemon

import (
	"context"
	"fmt"
	"os"
	"slices"
	"strings"
	"unicode"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Portable context assembly for related sessions branched from an existing
// thread:
//   - side chat (/btw): read-only quick question carrying parent context
//   - fork: independent branch of a thread to try an alternative approach
//   - in-place cross-provider handoff: continuing the same canonical thread on
//     another agent CLI (with full budgeted transcript or delta-only handoff
//     when switching back to an earlier provider) and stitching the timeline.

const (
	handoffMaxPages = 15
	// handoffClosingPages is how far back the message a segment closed at is
	// looked for, when its agent has had the thread again since: ten
	// thousand messages.
	handoffClosingPages = 250
	handoffBudgetBytes  = 16 * 1024
	handoffOpeningBytes = 1400
	handoffTurnBytes    = 2200
	handoffMaxFiles     = 20

	handoffBlockOpen  = "<agentman-handoff"
	handoffBlockClose = "</agentman-handoff>"
	handoffCursorPref = "hpos:"
)

type handoffTurn struct {
	role string
	text string
}

func kindDisplayName(kind protocol.Kind) string {
	switch kind {
	case protocol.KindClaude:
		return "Claude Code"
	case protocol.KindCodex:
		return "Codex"
	case protocol.KindCursorCLI:
		return "Cursor"
	case protocol.KindOpenCode:
		return "OpenCode"
	case protocol.KindKiro:
		return "Kiro"
	case protocol.KindAntigravity:
		return "Antigravity"
	case protocol.KindMuse:
		return "Muse"
	default:
		if kind == "" {
			return "Agent"
		}
		return string(kind)
	}
}

// stripHandoffPreamble removes a leading <agentman-handoff ...>...</agentman-handoff>
// wrapper so subsequent handoffs and thread mentions carry the user's real text
// rather than nested handoff preambles.
func stripHandoffPreamble(text string) string {
	trimmed := strings.TrimSpace(text)
	if !strings.HasPrefix(trimmed, handoffBlockOpen) {
		return text
	}
	end := strings.Index(trimmed, handoffBlockClose)
	if end < 0 {
		return text
	}
	return strings.TrimSpace(trimmed[end+len(handoffBlockClose):])
}

// sanitizeHandoffText removes control runes and Unicode bidi overrides so
// carried-over transcript excerpts pass containsTerminalControl and cannot
// inject terminal escape sequences into tmux-driven CLIs.
func sanitizeHandoffText(text string) string {
	text = strings.ReplaceAll(text, "\r\n", "\n")
	text = strings.ReplaceAll(text, "\r", "\n")
	var b strings.Builder
	b.Grow(len(text))
	for _, r := range text {
		if r == '\n' || r == '\t' {
			b.WriteRune(r)
			continue
		}
		if unicode.IsControl(r) || isBidiControl(r) {
			continue
		}
		b.WriteRune(r)
	}
	return strings.TrimSpace(b.String())
}

func (d *Daemon) resolveParentSession(ctx context.Context, sessionID string) (protocol.Session, bool) {
	d.mu.Lock()
	if s, ok := d.sessions[sessionID]; ok {
		d.mu.Unlock()
		return s, true
	}
	d.mu.Unlock()
	if s, ok := d.folders.get(sessionID); ok {
		return s, true
	}
	if d.reopenFromSearch(ctx, sessionID) {
		if s, ok := d.folders.get(sessionID); ok {
			return s, true
		}
	}
	return d.savedSession(sessionID)
}

func formatMessageForHandoff(m protocol.Message) (handoffTurn, bool) {
	if m.IsSidechain || m.Role == protocol.RoleSystem {
		return handoffTurn{}, false
	}
	if m.Tool != nil {
		name := sanitizeHandoffText(m.Tool.Name)
		if name == "" {
			return handoffTurn{}, false
		}
		summary := name
		detail := m.Tool.Title
		if detail == "" {
			detail = m.Tool.Summary
		}
		if detail != "" {
			summary += ": " + truncateUTF8(sanitizeHandoffText(detail), 140, "…")
		}
		if m.Tool.Status != "" {
			summary += " (" + string(m.Tool.Status) + ")"
		}
		return handoffTurn{role: "tool", text: "[" + summary + "]"}, true
	}
	text := sanitizeHandoffText(stripReferencedContext(stripHandoffPreamble(m.Text)))
	if text == "" {
		return handoffTurn{}, false
	}
	if m.Role == protocol.RoleUser {
		if isCompactionSummary(text) || strings.HasPrefix(text, "[Request interrupted by user") {
			return handoffTurn{}, false
		}
		return handoffTurn{role: "user", text: text}, true
	}
	if m.Role == protocol.RoleAssistant {
		return handoffTurn{role: "assistant", text: text}, true
	}
	return handoffTurn{}, false
}

func (d *Daemon) readSessionChronological(ctx context.Context, sessionID, nativeKey string) ([]protocol.Message, error) {
	read := func(id string) ([]protocol.Message, error) {
		var all []protocol.Message
		cursor := ""
		for range handoffMaxPages {
			page, err := d.registry.Page(ctx, id, cursor, maxPageMessages)
			if err != nil && cursor == "" && d.reopenFromSearch(ctx, id) {
				page, err = d.registry.Page(ctx, id, cursor, maxPageMessages)
			}
			if err != nil {
				if len(all) > 0 {
					break
				}
				return nil, err
			}
			for _, m := range slices.Backward(page.Messages) {
				all = append(all, m)
			}
			if !page.HasMore || page.NextCursor == "" || page.NextCursor == cursor || ctx.Err() != nil {
				break
			}
			cursor = page.NextCursor
		}
		slices.Reverse(all)
		return all, nil
	}
	msgs, err := read(sessionID)
	if (err != nil || len(msgs) == 0) && nativeKey != "" && nativeKey != sessionID {
		if alt, altErr := read(nativeKey); altErr == nil && len(alt) > 0 {
			return alt, nil
		}
	}
	return msgs, err
}

func sliceSegmentMessages(msgs []protocol.Message, fromID, toID string) []protocol.Message {
	if len(msgs) == 0 {
		return nil
	}
	start := 0
	if fromID != "" {
		found := false
		for i, m := range msgs {
			if m.ID == fromID {
				start = i + 1
				found = true
				break
			}
		}
		if !found {
			// FromMessageID fell out of our page window; keep from start.
			start = 0
		}
	}
	end := len(msgs)
	if toID != "" {
		for i := start; i < len(msgs); i++ {
			if msgs[i].ID == toID {
				end = i + 1
				break
			}
		}
	}
	if start >= end {
		return nil
	}
	return append([]protocol.Message(nil), msgs[start:end]...)
}

func (d *Daemon) readSegmentMessages(ctx context.Context, seg handoffSegment) ([]protocol.Message, error) {
	all, err := d.readSessionChronological(ctx, seg.SessionID, seg.NativeKey)
	if err != nil {
		return nil, err
	}
	return sliceSegmentMessages(all, seg.FromMessageID, seg.ToMessageID), nil
}

func (d *Daemon) lastMessageID(ctx context.Context, sessionID string) string {
	id, _ := d.lastMessageMeta(ctx, sessionID)
	return id
}

func (d *Daemon) lastMessageMeta(ctx context.Context, sessionID string) (string, int64) {
	page, err := d.registry.Page(ctx, sessionID, "", maxPageMessages)
	if err != nil || len(page.Messages) == 0 {
		return "", 0
	}
	last := page.Messages[len(page.Messages)-1]
	return last.ID, last.Ts
}

func (d *Daemon) setHandoffFloor(sessionID string, ts int64) {
	if sessionID == "" || ts <= 0 {
		return
	}
	d.mu.Lock()
	if d.handoffFloors == nil {
		d.handoffFloors = map[string]int64{}
	}
	d.handoffFloors[sessionID] = ts
	d.mu.Unlock()
}

// clampLiveHandoffMessages ensures live Follow messages for an active
// handed-off segment never sort above its handoff divider (for example when a
// newly launched provider records whole-second timestamps earlier than the
// outgoing segment's millisecond timestamp).
func (d *Daemon) clampLiveHandoffMessages(sessionID string, batch []protocol.Message) {
	if len(batch) == 0 {
		return
	}
	thread := d.links.handoffThreadFor(sessionID)
	if thread == nil || len(thread.Segments) <= 1 {
		return
	}
	lastSeg := thread.Segments[len(thread.Segments)-1]
	if lastSeg.SessionID != sessionID && lastSeg.NativeKey != sessionID {
		return
	}
	d.mu.Lock()
	floor := d.handoffFloors[sessionID]
	if floor == 0 && lastSeg.SessionID != sessionID {
		floor = d.handoffFloors[lastSeg.SessionID]
	}
	d.mu.Unlock()
	if floor == 0 {
		floor = lastSeg.StartedAt
	}
	if floor <= 0 {
		return
	}
	next := floor + 1
	for i := range batch {
		if batch[i].Ts <= floor {
			batch[i].Ts = next
			next++
		} else if batch[i].Ts >= next {
			next = batch[i].Ts + 1
		}
	}
}

func budgetHandoffTurns(all []handoffTurn, totalBudget, openingMax, turnMax int, keepOpening bool) (opening string, recent []handoffTurn, omitted int) {
	if len(all) == 0 {
		return "", nil, 0
	}
	openingIdx := -1
	if keepOpening {
		for i, t := range all {
			if t.role == "user" {
				opening = truncateUTF8(t.text, openingMax, "…")
				openingIdx = i
				break
			}
		}
	}

	budget := totalBudget - len(opening)
	minFloor := min(4096, max(512, totalBudget/2))
	if budget < minFloor {
		budget = minFloor
	}
	var kept []handoffTurn // newest-first while filling budget
	used := 0
	includedOpening := false
	for i := len(all) - 1; i >= 0; i-- {
		t := all[i]
		// Collapse consecutive tool noise so user/assistant turns stay rich.
		if t.role == "tool" && len(kept) > 0 && kept[len(kept)-1].role == "tool" {
			omitted++
			continue
		}
		t.text = truncateUTF8(t.text, turnMax, "…")
		cost := len(t.text) + 16
		if used+cost > budget && len(kept) >= 2 {
			omitted += i + 1
			break
		}
		kept = append(kept, t)
		used += cost
		if i == openingIdx {
			includedOpening = true
		}
	}
	slices.Reverse(kept)
	if includedOpening {
		opening = ""
	}
	return opening, kept, omitted
}

func (d *Daemon) collectHandoffTranscript(ctx context.Context, sessionID string) (opening string, recent []handoffTurn, omitted int) {
	return d.collectHandoffTranscriptWithBudget(ctx, sessionID, handoffBudgetBytes, handoffOpeningBytes, handoffTurnBytes)
}

func (d *Daemon) collectHandoffTranscriptWithBudget(ctx context.Context, sessionID string, totalBudget, openingMax, turnMax int) (opening string, recent []handoffTurn, omitted int) {
	if thread := d.links.handoffThreadFor(sessionID); thread != nil && len(thread.Segments) > 1 {
		return d.collectSegmentsTranscript(ctx, thread.Segments, totalBudget, openingMax, turnMax, true)
	}
	msgs, err := d.readSessionChronological(ctx, sessionID, "")
	if err != nil || len(msgs) == 0 {
		return "", nil, 0
	}
	var all []handoffTurn
	for _, m := range msgs {
		if t, ok := formatMessageForHandoff(m); ok {
			all = append(all, t)
		}
	}
	return budgetHandoffTurns(all, totalBudget, openingMax, turnMax, true)
}

func (d *Daemon) collectSegmentsTranscript(
	ctx context.Context,
	segments []handoffSegment,
	totalBudget, openingMax, turnMax int,
	keepOpening bool,
) (opening string, recent []handoffTurn, omitted int) {
	var all []handoffTurn
	for _, seg := range segments {
		msgs, err := d.readSegmentMessages(ctx, seg)
		if err != nil {
			continue
		}
		for _, m := range msgs {
			if t, ok := formatMessageForHandoff(m); ok {
				all = append(all, t)
			}
		}
	}
	return budgetHandoffTurns(all, totalBudget, openingMax, turnMax, keepOpening)
}

func gitContextSummary(ctx context.Context, cwd string) string {
	if cwd == "" {
		return ""
	}
	state, err := gitState(ctx, cwd)
	if err != nil || state == nil {
		return ""
	}
	var lines []string
	if state.Branch != "" {
		lines = append(lines, "Branch: "+sanitizeHandoffText(state.Branch))
	}
	if out, _, err := runGit(ctx, cwd, "status", "--porcelain=v1", "--untracked-files=normal"); err == nil {
		var files []string
		for _, line := range strings.Split(strings.TrimRight(out, "\n"), "\n") {
			if strings.TrimSpace(line) == "" {
				continue
			}
			if hasPrivatePathSegment(porcelainFilePath(line)) {
				continue
			}
			files = append(files, sanitizeHandoffText(line))
			if len(files) >= handoffMaxFiles {
				break
			}
		}
		if len(files) > 0 {
			lines = append(lines, "Working tree changes:\n  "+strings.Join(files, "\n  "))
		}
	}
	return strings.Join(lines, "\n")
}

func buildRelatedPrompt(relation string, parent protocol.Session, targetKind protocol.Kind, opening string, recent []handoffTurn, omitted int, gitInfo, userText string, attachmentPaths []string) string {
	switch relation {
	case protocol.RelationHandoff:
		return buildInPlaceHandoffPrompt("full", parent, targetKind, opening, recent, omitted, gitInfo, userText, attachmentPaths)
	case protocol.RelationSide:
		return buildInPlaceHandoffPrompt("side", parent, targetKind, opening, recent, omitted, gitInfo, userText, attachmentPaths)
	case protocol.RelationFork:
		return buildInPlaceHandoffPrompt("fork", parent, targetKind, opening, recent, omitted, gitInfo, userText, attachmentPaths)
	}
	return buildInPlaceHandoffPrompt("full", parent, targetKind, opening, recent, omitted, gitInfo, userText, attachmentPaths)
}

func writeCarriedContext(b *strings.Builder, gitInfo, opening string, recent []handoffTurn, omitted int) {
	if gitInfo != "" {
		b.WriteString("\n<workspace_state>\n")
		b.WriteString(gitInfo)
		b.WriteString("\n</workspace_state>\n")
	}
	if opening != "" || len(recent) > 0 {
		b.WriteString("\n<carried_context>\n")
		if opening != "" {
			b.WriteString("Original request:\n")
			b.WriteString(opening)
			b.WriteString("\n\n")
		}
		if omitted > 0 {
			fmt.Fprintf(b, "[%d earlier messages omitted for brevity]\n\n", omitted)
		}
		for _, turn := range recent {
			switch turn.role {
			case "user":
				b.WriteString("User: ")
			case "assistant":
				b.WriteString("Assistant: ")
			default:
				b.WriteString("Tool: ")
			}
			b.WriteString(turn.text)
			b.WriteString("\n\n")
		}
		b.WriteString("</carried_context>\n")
	}
}

func buildInPlaceHandoffPrompt(
	mode string,
	from protocol.Session,
	targetKind protocol.Kind,
	opening string,
	recent []handoffTurn,
	omitted int,
	gitInfo string,
	userText string,
	attachmentPaths []string,
) string {
	if mode == "" {
		mode = "full"
	}
	fromLabel := sanitizeHandoffText(from.Name)
	if fromLabel == "" {
		fromLabel = kindDisplayName(from.Kind)
	}

	var header strings.Builder
	fmt.Fprintf(&header, `<agentman-handoff from="%s" to="%s" mode="%s">`+"\n",
		escapeMentionAttr(string(from.Kind)),
		escapeMentionAttr(string(targetKind)),
		escapeMentionAttr(mode),
	)
	switch mode {
	case "delta":
		fmt.Fprintf(&header, "You (%s) are resuming this thread after %s handled the intervening turns below in the same workspace.\n",
			kindDisplayName(targetKind), kindDisplayName(from.Kind))
		header.WriteString("Continue seamlessly with full awareness of those updates without repeating completed work.\n")
	case "side":
		fmt.Fprintf(&header, "You are an isolated side chat (/btw) attached to an active %s conversation (%q).\n",
			from.Kind, fromLabel)
		header.WriteString("Answer the user's side question concisely using the context below. Do not modify workspace files or run destructive commands unless explicitly asked.\n")
	case "fork":
		fmt.Fprintf(&header, "You are a forked branch of a %s conversation (%q), exploring an independent path from this point.\n",
			from.Kind, fromLabel)
		header.WriteString("Continue independently from the context below without repeating already-completed work.\n")
	default:
		fmt.Fprintf(&header, "You (%s) are taking over an in-progress conversation (%q) handed off from %s in the same workspace.\n",
			kindDisplayName(targetKind), fromLabel, kindDisplayName(from.Kind))
		header.WriteString("Continue seamlessly from the context below without repeating already-completed work.\n")
	}

	writeCarriedContext(&header, gitInfo, opening, recent, omitted)
	header.WriteString(handoffBlockClose)

	cleaned := sanitizeHandoffText(userText)
	if len(attachmentPaths) > 0 {
		prefix := strings.Join(attachmentPaths, " ")
		if cleaned != "" {
			cleaned = prefix + " " + cleaned
		} else {
			cleaned = prefix
		}
	}
	if cleaned == "" {
		switch mode {
		case "side":
			cleaned = "Acknowledge briefly that you have the parent context and are ready for a quick side question."
		case "fork":
			cleaned = "Context has been carried over to this forked thread. Briefly summarize where things stand and wait for my next instruction."
		default:
			cleaned = "Briefly acknowledge the handoff and where things stand, then wait for my next instruction."
		}
	}

	// Keep the user's message intact; trim only the handoff preamble if needed.
	maxHeader := maxMessageBytes - 512 - len(cleaned)
	preamble := sanitizeHandoffText(header.String())
	if maxHeader > 256 && len(preamble) > maxHeader {
		cut := maxHeader - len(handoffBlockClose) - 4
		if cut > 128 {
			preamble = truncateUTF8(preamble, cut, "…") + "\n" + handoffBlockClose
		}
	}
	return preamble + "\n\n" + cleaned
}

// withUploads says in a started session's event how many pictures went with it.
func withUploads(event protocol.Event, paths []string) protocol.Event {
	if event.Type == protocol.EvtSessionStarted {
		event.Uploads = len(paths)
	}
	return event
}

func (d *Daemon) startRelatedSession(ctx context.Context, req protocol.Request, relation string, attachmentPaths []string) protocol.Event {
	d.mu.Lock()
	if id := d.launches[req.ClientID]; id != "" {
		d.mu.Unlock()
		return protocol.Event{Type: protocol.EvtSessionStarted, SessionID: id, ClientID: req.ClientID}
	}
	d.mu.Unlock()

	parent, ok := d.resolveParentSession(ctx, req.SessionID)
	if !ok || parent.Cwd == "" {
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: "that session is no longer available"}
	}
	if info, err := os.Stat(parent.Cwd); err != nil || !info.IsDir() {
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: "that session's folder is no longer on disk"}
	}

	targetKind := req.Kind
	if targetKind == "" {
		targetKind = parent.Kind
	}
	if !isLaunchableKind(targetKind) {
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: "cannot start a session of that kind"}
	}

	opening, recent, omitted := d.collectHandoffTranscript(ctx, parent.ID)
	gitInfo := gitContextSummary(ctx, parent.Cwd)
	userText := d.appendMentionContext(ctx, parent.Cwd, req.Text, req.References)
	prompt := buildRelatedPrompt(relation, parent, targetKind, opening, recent, omitted, gitInfo, userText, attachmentPaths)

	id, err := d.launchInDirectory(ctx, targetKind, parent.Cwd, prompt, attachmentPaths)
	if err != nil {
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
	}

	d.mu.Lock()
	d.launches[req.ClientID] = id
	links := d.links
	names := d.names
	d.mu.Unlock()

	_ = links.set(id, parent.ID, relation)
	parentID := parent.ID
	if linked := links.apply(protocol.Session{ID: id, Kind: targetKind}); linked.ParentSessionID != "" {
		parentID = linked.ParentSessionID
	}
	var appliedName string
	if names != nil {
		base := strings.TrimSpace(parent.Name)
		if base == "" {
			base = string(parent.Kind)
		}
		var label string
		switch relation {
		case protocol.RelationSide:
			q := strings.TrimSpace(req.Text)
			if q != "" {
				label = truncateUTF8(q, 54, "…")
			} else {
				label = "Side: " + base
			}
		case protocol.RelationFork:
			label = "Fork: " + base
		}
		if cleaned, err := cleanSessionName(truncateUTF8(label, maxSessionName, "…")); err == nil && cleaned != "" {
			_ = names.set(id, cleaned)
			appliedName = cleaned
		}
	}

	// If a discovery sweep raced ahead of links.set/names.set, patch the live
	// record immediately so side chats never flash in the top-level list.
	d.mu.Lock()
	if existing, ok := d.sessions[id]; ok {
		existing.ParentSessionID = parentID
		existing.Relation = relation
		if appliedName != "" {
			existing.Name = appliedName
		}
		d.sessions[id] = existing
		updated := existing
		d.mu.Unlock()
		_ = d.sink.Send(protocol.Event{Type: protocol.EvtSessionUpdate, Session: &updated})
	} else {
		d.mu.Unlock()
	}

	return protocol.Event{Type: protocol.EvtSessionStarted, SessionID: id, ClientID: req.ClientID}
}

// findReusableHandoffTarget checks whether an earlier segment of `thread`
// already runs `targetKind` in a live, injectable session so switching back
// can resume it with a delta-only handoff rather than spawning a fresh CLI.
func (d *Daemon) findReusableHandoffTarget(thread *handoffThread, currentID string, targetKind protocol.Kind) (int, protocol.Session, bool) {
	if thread == nil {
		return -1, protocol.Session{}, false
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	for i := len(thread.Segments) - 1; i >= 0; i-- {
		seg := thread.Segments[i]
		if seg.Kind != targetKind || seg.SessionID == currentID {
			continue
		}
		candidates := []string{seg.SessionID}
		if seg.NativeKey != "" && seg.NativeKey != seg.SessionID {
			candidates = append(candidates, seg.NativeKey)
		}
		for _, cid := range candidates {
			if live, ok := d.sessions[cid]; ok && live.State != protocol.StateEnded && live.Inject != protocol.InjectNone {
				return i, live, true
			}
		}
	}
	return -1, protocol.Session{}, false
}

// switchAgentInPlace continues an existing thread on another provider without
// creating a second sidebar thread:
//   - If an earlier segment of this thread already runs the target provider
//     live, delivers only the intervening delta turns directly into it.
//   - Otherwise launches the target provider in the same workspace with a
//     budgeted transcript across the thread's full segment history.
//   - Marks predecessor sessions SupersededBy so the sidebar stays one row and
//     FetchMessages stitches the full timeline with inline switch dividers.
func (d *Daemon) switchAgentInPlace(ctx context.Context, req protocol.Request, attachmentPaths []string) protocol.Event {
	d.mu.Lock()
	if id := d.launches[req.ClientID]; id != "" {
		d.mu.Unlock()
		return protocol.Event{Type: protocol.EvtSessionStarted, SessionID: id, ClientID: req.ClientID}
	}
	d.mu.Unlock()

	current, ok := d.resolveParentSession(ctx, req.SessionID)
	if !ok || current.Cwd == "" {
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: "that session is no longer available"}
	}
	if info, err := os.Stat(current.Cwd); err != nil || !info.IsDir() {
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: "that session's folder is no longer on disk"}
	}

	targetKind := req.Kind
	if !isLaunchableKind(targetKind) {
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: "choose an agent to switch to"}
	}

	userText := d.appendMentionContext(ctx, current.Cwd, req.Text, req.References)
	fromLastID, fromLastTs := d.lastMessageMeta(ctx, current.ID)
	gitInfo := gitContextSummary(ctx, current.Cwd)

	existingThread := d.links.handoffThreadFor(current.ID)

	var (
		newActiveID string
		appliedMode string
		toFromMsgID string
		appliedName string
		targetModel = req.Model
	)

	if prevIdx, reusable, canReuse := d.findReusableHandoffTarget(existingThread, current.ID, targetKind); canReuse {
		// Delta handoff back to an already-live session of targetKind.
		deltaSegments := append([]handoffSegment(nil), existingThread.Segments[prevIdx+1:]...)
		if len(deltaSegments) > 0 && fromLastID != "" {
			deltaSegments[len(deltaSegments)-1].ToMessageID = fromLastID
		}
		opening, recent, omitted := d.collectSegmentsTranscript(ctx, deltaSegments, handoffBudgetBytes, handoffOpeningBytes, handoffTurnBytes, false)
		handoffPrompt := buildInPlaceHandoffPrompt("delta", current, targetKind, opening, recent, omitted, gitInfo, userText, nil)

		// Capture the reusable session's tail BEFORE delivering the delta turn
		// so the new segment starts strictly after previously shown turns and
		// includes the message we are about to deliver.
		toFromMsgID = d.lastMessageID(ctx, reusable.ID)
		if toFromMsgID == "" {
			toFromMsgID = existingThread.Segments[prevIdx].ToMessageID
		}

		if targetModel != "" && targetModel != reusable.Model {
			_ = d.registry.SetModel(ctx, reusable.ID, targetModel)
		} else if targetModel == "" {
			targetModel = reusable.Model
		}
		if _, err := d.deliver(ctx, reusable.ID, handoffPrompt, attachmentPaths); err != nil {
			return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
		}

		newActiveID = reusable.ID
		appliedMode = "delta"
	} else {
		// Fresh provider launch carrying budgeted history across the whole chain.
		var opening string
		var recent []handoffTurn
		var omitted int
		if existingThread != nil && len(existingThread.Segments) > 0 {
			segs := append([]handoffSegment(nil), existingThread.Segments...)
			if fromLastID != "" {
				segs[len(segs)-1].ToMessageID = fromLastID
			}
			opening, recent, omitted = d.collectSegmentsTranscript(ctx, segs, handoffBudgetBytes, handoffOpeningBytes, handoffTurnBytes, true)
		} else {
			opening, recent, omitted = d.collectHandoffTranscript(ctx, current.ID)
		}

		handoffPrompt := buildInPlaceHandoffPrompt("full", current, targetKind, opening, recent, omitted, gitInfo, userText, attachmentPaths)
		id, err := d.launchInDirectory(ctx, targetKind, current.Cwd, handoffPrompt, attachmentPaths)
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
		}
		if targetModel != "" {
			_ = d.registry.SetModel(ctx, id, targetModel)
		}
		newActiveID = id
		appliedMode = "full"

		if d.names != nil {
			base := strings.TrimSpace(current.Name)
			if base == "" {
				base = kindDisplayName(current.Kind)
			}
			if cleaned, err := cleanSessionName(truncateUTF8(base, maxSessionName, "…")); err == nil && cleaned != "" {
				_ = d.names.set(id, cleaned)
				appliedName = cleaned
			}
		}
	}

	thread, _ := d.links.recordHandoff(current, fromLastID, newActiveID, targetKind, targetModel, appliedMode, toFromMsgID)
	if fromLastTs > 0 {
		d.setHandoffFloor(newActiveID, fromLastTs+1)
	}

	d.mu.Lock()
	d.launches[req.ClientID] = newActiveID
	var updates []protocol.Session
	if thread != nil {
		for _, seg := range thread.Segments {
			for _, cid := range []string{seg.SessionID, seg.NativeKey} {
				if cid == "" {
					continue
				}
				live, ok := d.sessions[cid]
				if !ok {
					continue
				}
				patched := d.links.apply(live)
				if cid == newActiveID && appliedName != "" {
					patched.Name = appliedName
				}
				if !live.SameAs(patched) {
					d.sessions[cid] = patched
					updates = append(updates, patched)
				}
			}
		}
	}
	d.mu.Unlock()

	for i := range updates {
		u := updates[i]
		_ = d.sink.Send(protocol.Event{Type: protocol.EvtSessionUpdate, Session: &u})
	}

	return protocol.Event{Type: protocol.EvtSessionStarted, SessionID: newActiveID, ClientID: req.ClientID}
}

func handoffDividerText(fromKind, toKind protocol.Kind, toModel, mode string) string {
	target := kindDisplayName(toKind)
	if toModel != "" {
		target += " · " + toModel
	}
	if mode == "delta" {
		return "Switched back to " + target
	}
	return fmt.Sprintf("Switched from %s to %s", kindDisplayName(fromKind), target)
}
