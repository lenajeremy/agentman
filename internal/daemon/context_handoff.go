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
//   - cross-provider handoff: continuing an active thread on another agent CLI

const (
	handoffMaxPages      = 15
	handoffBudgetBytes   = 16 * 1024
	handoffOpeningBytes  = 1400
	handoffTurnBytes     = 2200
	handoffMaxFiles      = 20
)

type handoffTurn struct {
	role string
	text string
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
	return protocol.Session{}, false
}

func formatMessageForHandoff(m protocol.Message) (handoffTurn, bool) {
	if m.IsSidechain {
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
	text := sanitizeHandoffText(stripReferencedContext(m.Text))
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

func (d *Daemon) collectHandoffTranscript(ctx context.Context, sessionID string) (opening string, recent []handoffTurn, omitted int) {
	return d.collectHandoffTranscriptWithBudget(ctx, sessionID, handoffBudgetBytes, handoffOpeningBytes, handoffTurnBytes)
}

func (d *Daemon) collectHandoffTranscriptWithBudget(ctx context.Context, sessionID string, totalBudget, openingMax, turnMax int) (opening string, recent []handoffTurn, omitted int) {
	var all []handoffTurn
	cursor := ""
	for range handoffMaxPages {
		page, err := d.registry.Page(ctx, sessionID, cursor, maxPageMessages)
		if err != nil && cursor == "" && d.reopenFromSearch(ctx, sessionID) {
			page, err = d.registry.Page(ctx, sessionID, cursor, maxPageMessages)
		}
		if err != nil {
			break
		}
		for _, m := range slices.Backward(page.Messages) {
			if t, ok := formatMessageForHandoff(m); ok {
				all = append(all, t)
			}
		}
		if !page.HasMore || page.NextCursor == "" || page.NextCursor == cursor || ctx.Err() != nil {
			break
		}
		cursor = page.NextCursor
	}
	if len(all) == 0 {
		return "", nil, 0
	}
	// all is newest-first; reverse to chronological order.
	slices.Reverse(all)

	// Preserve the original opening user request separately when history is long.
	openingIdx := -1
	for i, t := range all {
		if t.role == "user" {
			opening = truncateUTF8(t.text, openingMax, "…")
			openingIdx = i
			break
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

func buildRelatedPrompt(relation string, parent protocol.Session, targetKind protocol.Kind, opening string, recent []handoffTurn, omitted int, gitInfo, userText string) string {
	var b strings.Builder
	parentLabel := sanitizeHandoffText(parent.Name)
	if parentLabel == "" {
		parentLabel = string(parent.Kind)
	}
	switch relation {
	case protocol.RelationSide:
		fmt.Fprintf(&b, "You are an isolated side chat (/btw) attached to an active %s conversation (%q).\n", parent.Kind, parentLabel)
		b.WriteString("Answer the user's side question concisely using the context below. Do not modify workspace files or run destructive commands unless explicitly asked.\n")
	case protocol.RelationFork:
		fmt.Fprintf(&b, "You are a forked branch of a %s conversation (%q), exploring an independent path from this point.\n", parent.Kind, parentLabel)
	case protocol.RelationHandoff:
		fmt.Fprintf(&b, "You (%s) are taking over an in-progress conversation handed off from %s (%q) in the same workspace.\n", targetKind, parent.Kind, parentLabel)
		b.WriteString("Continue seamlessly from the context below without repeating already-completed work.\n")
	}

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
			fmt.Fprintf(&b, "[%d earlier messages omitted for brevity]\n\n", omitted)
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

	cleaned := sanitizeHandoffText(userText)
	switch relation {
	case protocol.RelationSide:
		if cleaned != "" {
			b.WriteString("\nSide question:\n")
			b.WriteString(cleaned)
		} else {
			b.WriteString("\nAcknowledge briefly that you have the parent context and are ready for a quick side question.")
		}
	case protocol.RelationFork:
		if cleaned != "" {
			b.WriteString("\nNext instruction for this fork:\n")
			b.WriteString(cleaned)
		} else {
			b.WriteString("\nContext has been carried over to this forked thread. Briefly summarize where things stand and wait for my next instruction.")
		}
	case protocol.RelationHandoff:
		if cleaned != "" {
			b.WriteString("\nNext instruction:\n")
			b.WriteString(cleaned)
		} else {
			b.WriteString("\nBriefly acknowledge the handoff and where things stand, then wait for my next instruction.")
		}
	}

	prompt := sanitizeHandoffText(b.String())
	if len(prompt) > maxMessageBytes-256 {
		prompt = truncateUTF8(prompt, maxMessageBytes-256, "…")
	}
	return prompt
}

func (d *Daemon) startRelatedSession(ctx context.Context, req protocol.Request, relation string) protocol.Event {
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
	prompt := buildRelatedPrompt(relation, parent, targetKind, opening, recent, omitted, gitInfo, req.Text)

	id, err := d.launchInDirectory(ctx, targetKind, parent.Cwd, prompt)
	if err != nil {
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
	}

	d.mu.Lock()
	d.launches[req.ClientID] = id
	links := d.links
	names := d.names
	d.mu.Unlock()

	_ = links.set(id, parent.ID, relation)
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
		case protocol.RelationHandoff:
			label = base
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
		existing.ParentSessionID = parent.ID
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
