package source

import (
	"fmt"
	"regexp"
	"strings"
)

// agy writes nothing while it thinks.
//
// Claude and Codex append to their transcripts as a reply forms, so following
// the file streams the answer. agy writes each step only once that step is
// finished — Kiro, too, writes a reply only once it is complete — so a reply
// lands as one PLANNER_RESPONSE record, status DONE: measured here at a
// 1,500-word reply landing as a single 24 KB jump thirty seconds after the
// prompt. Its chunk shards and its SQLite conversation are written at the same
// moment, so there is no second file to watch.
//
// The reply does exist somewhere while it is being written: the terminal. agy
// renders to the normal screen rather than the alternate one, so tmux keeps
// the scrolled-off part in its history and the whole partial answer can be
// read back.
//
// What comes out of that is a preview, not the transcript. It is wrapped to
// the pane's width, its markdown has already been rendered to text, and any
// of it older than the scrollback is gone. That is the trade: thirty seconds
// of nothing, or thirty seconds of the answer appearing as it is written,
// replaced by the authoritative text the moment the record lands. The
// provisional message carries the id the finished step will use, so the
// replacement is the same row changing rather than a second one arriving.

// antigravityStreamID names the provisional message for a step.
//
// The same id the finished record will carry, so the row updates in place
// rather than a second one arriving beneath it.
func antigravityStreamID(step int) string {
	return fmt.Sprintf("s%06d", step)
}

// antigravityScrollbackLines bounds how much history one capture reads.
//
// Generous enough to keep a carried-context handoff prompt plus a long reply
// inside scrollback while staying cheap to capture every second.
const antigravityScrollbackLines = 1200

// antigravityPartialReply extracts the reply being written from a pane.
//
// Returns "" when the pane shows no reply in progress, which is the common
// case and must not produce an empty message.
//
// The reply being written is whatever follows the latest thing agy drew at
// column zero: the echoed prompt ("> …"), or a tool call ("● Bash(ls)"), after
// which the model writes the reply to that call's result. The reply itself is
// indented by two spaces, so anything else at column zero below that point —
// a tool row's wrapped tail, a permission heading, a tip — is interface.
func antigravityPartialReply(pane string) string {
	return antigravityPartialReplyWithPrompt(pane, "")
}

// antigravityPartialReplyWithPrompt extracts the reply being written from a
// pane, using lastPrompt (from the transcript's newest USER_INPUT) to skip
// multi-paragraph echoed prompts (such as handoff or mention context envelopes)
// accurately without mistaking indented prompt paragraphs for assistant output.
func antigravityPartialReplyWithPrompt(pane, lastPrompt string) string {
	lines := strings.Split(strings.ReplaceAll(pane, "\r\n", "\n"), "\n")
	lines = dropAntigravityFooter(lines)

	start := -1
	for i := len(lines) - 1; i >= 0; i-- {
		if strings.HasPrefix(lines[i], "> ") || strings.HasPrefix(lines[i], "● ") {
			start = i
			break
		}
	}
	if start < 0 {
		return ""
	}

	body := lines[start+1:]
	promptConsumed := true
	promptCompact := compactNonSpace(lastPrompt)
	if strings.HasPrefix(lines[start], "> ") {
		body, promptConsumed = skipAntigravityEchoedPrompt(lines[start:], promptCompact)
	}

	kept := make([]string, 0, len(body))
	skipThoughtSummary := false
	inIndentedChrome := false
	for _, line := range body {
		line = strings.TrimRight(line, " \t")
		trimmed := strings.TrimSpace(line)
		if skipThoughtSummary {
			// The one-line summary agy prints directly under "▸ Thought for 8s"
			// (whether truncated with "…"/"..." or short enough to fit on one line).
			skipThoughtSummary = false
			if trimmed != "" && strings.HasPrefix(line, " ") && !strings.HasPrefix(trimmed, "▸") {
				continue
			}
		}
		if inIndentedChrome {
			// Continuation lines of a wrapped spinner ("⣟ …") or multi-line
			// tool output ("  ⎿  …") stay indented until a blank line or
			// column-zero marker.
			if trimmed == "" || !strings.HasPrefix(line, " ") || strings.HasPrefix(trimmed, "▸") {
				inIndentedChrome = false
			} else {
				continue
			}
		}
		switch {
		case trimmed == "":
			kept = append(kept, "")
			continue
		case strings.HasPrefix(trimmed, "▸"):
			// "Thought for 8s" and its collapsed summary are chrome, not the
			// answer; the transcript does not record them either. A queued
			// message is drawn the same way without a summary beneath it.
			skipThoughtSummary = strings.HasPrefix(trimmed, "▸ Thought")
			continue
		case isAntigravitySpinner(trimmed),
			strings.HasPrefix(trimmed, "⎿"),
			strings.HasPrefix(trimmed, "┃"):
			inIndentedChrome = true
			continue
		case !strings.HasPrefix(line, " "):
			// Column zero: a tool row's wrapped tail, a heading, a spinner,
			// "└ Tip:". The reply is always indented.
			continue
		case strings.HasPrefix(trimmed, "Tip:"),
			antigravityArtifactNotice.MatchString(trimmed):
			continue
		}
		kept = append(kept, strings.TrimPrefix(line, "  "))
	}

	reply := strings.Trim(strings.Join(kept, "\n"), " \n")
	if reply == "" {
		return ""
	}
	if promptCompact != "" {
		replyCompact := compactNonSpace(reply)
		if replyCompact != "" && strings.Contains(promptCompact, replyCompact) {
			if !promptConsumed || len(replyCompact) >= 24 {
				return ""
			}
		}
	}
	return reply
}

// skipAntigravityEchoedPrompt advances past an echoed "> …" prompt (which may
// span many paragraphs with blank lines and terminal wrapping) and returns the
// remaining lines and whether the full prompt was cleanly matched.
func skipAntigravityEchoedPrompt(lines []string, promptCompact string) ([]string, bool) {
	if len(lines) <= 1 {
		return nil, false
	}
	firstCompact := compactNonSpace(strings.TrimPrefix(lines[0], "> "))
	if promptCompact != "" && firstCompact != "" && strings.HasPrefix(promptCompact, firstCompact) {
		pos := len(firstCompact)
		for i := 1; i < len(lines); i++ {
			line := lines[i]
			trimmed := strings.TrimSpace(line)
			// Column-0 "▸" ("▸ Thought for 6s") is always model output; echoed
			// prompt lines after line 0 are indented by two spaces.
			if strings.HasPrefix(line, "▸") {
				return lines[i:], true
			}
			if trimmed == "" {
				if pos >= len(promptCompact) {
					return lines[i:], true
				}
				continue
			}
			if !strings.HasPrefix(line, " ") {
				return lines[i:], pos >= len(promptCompact)
			}
			if isAntigravitySpinner(trimmed) || strings.HasPrefix(trimmed, "Tip:") ||
				strings.HasPrefix(trimmed, "⎿") || strings.HasPrefix(trimmed, "┃") ||
				antigravityArtifactNotice.MatchString(trimmed) {
				return lines[i:], pos >= len(promptCompact)
			}
			if pos >= len(promptCompact) {
				return lines[i:], true
			}
			lineCompact := compactNonSpace(strings.TrimPrefix(line, "  "))
			if lineCompact == "" {
				continue
			}
			if strings.HasPrefix(promptCompact[pos:], lineCompact) {
				pos += len(lineCompact)
				continue
			}
			// Tolerate small terminal reformatting (e.g. shortened mention or
			// path) by checking forward in the remaining prompt.
			if len(lineCompact) >= 4 {
				if idx := strings.Index(promptCompact[pos:], lineCompact); idx >= 0 && idx <= 512 {
					pos += idx + len(lineCompact)
					continue
				}
			}
			// If a later line still matches the end of the prompt, skip past it
			// rather than leaking the middle of the prompt as assistant output.
			if tailIdx := findPromptTailInLines(lines[i:], promptCompact[pos:]); tailIdx >= 0 {
				return lines[i+tailIdx+1:], true
			}
			return lines[i:], false
		}
		return nil, pos >= len(promptCompact)
	}

	// Standalone call (no lastPrompt) or agy collapsed/clipped line 0.
	// 1. Column-0 "▸" ("▸ Thought for …") always separates prompt from reply.
	for i := 1; i < len(lines); i++ {
		if strings.HasPrefix(lines[i], "▸") {
			return lines[i:], true
		}
	}
	// 2. If the echoed prompt starts with an Agentman wrapper envelope, skip
	//    past the closing tag (and any trailing user paragraph after it).
	if looksLikeAgentmanWrappedPrompt(lines) {
		if end := skipWrappedPromptEcho(lines); end >= 0 {
			return lines[end:], true
		}
		return nil, false
	}
	// 3. Single-paragraph fallback: prompt wraps onto indented lines until the
	//    first blank line or reasoning marker.
	body := lines[1:]
	for i, line := range body {
		if strings.TrimSpace(line) == "" || strings.HasPrefix(strings.TrimSpace(line), "▸") {
			return body[i:], false
		}
	}
	return nil, false
}

// findPromptTailInLines locates the last line in lines matching the tail of
// remainingPrompt (when at least 6 non-space bytes remain), returning its index
// or -1.
func findPromptTailInLines(lines []string, remainingPrompt string) int {
	if len(remainingPrompt) < 6 {
		return -1
	}
	anchor := remainingPrompt
	if len(anchor) > 40 {
		anchor = anchor[len(anchor)-40:]
	}
	for i := len(lines) - 1; i >= 0; i-- {
		line := lines[i]
		if strings.HasPrefix(line, "▸") || !strings.HasPrefix(line, " ") {
			continue
		}
		lc := compactNonSpace(strings.TrimPrefix(line, "  "))
		if len(lc) >= 6 && (strings.HasSuffix(anchor, lc) || strings.HasSuffix(lc, anchor)) {
			return i
		}
	}
	return -1
}

func looksLikeAgentmanWrappedPrompt(lines []string) bool {
	if len(lines) == 0 {
		return false
	}
	first := strings.TrimSpace(strings.TrimPrefix(lines[0], "> "))
	if strings.HasPrefix(first, "<agentman-handoff") || strings.HasPrefix(first, "<referenced_context>") {
		return true
	}
	limit := min(len(lines), 8)
	for _, line := range lines[1:limit] {
		t := strings.TrimSpace(line)
		if strings.HasPrefix(t, "<agentman-handoff") || strings.HasPrefix(t, "<referenced_context>") {
			return true
		}
	}
	return false
}

// skipWrappedPromptEcho advances past </referenced_context> (if present, since
// mentions sit at the end of a prompt) or </agentman-handoff> (plus the user's
// following prompt paragraph, if any). Returns -1 if no closing tag has
// appeared yet.
func skipWrappedPromptEcho(lines []string) int {
	for i := len(lines) - 1; i >= 0; i-- {
		if strings.Contains(strings.TrimSpace(lines[i]), "</referenced_context>") {
			return i + 1
		}
	}
	for i := 0; i < len(lines); i++ {
		if strings.Contains(strings.TrimSpace(lines[i]), "</agentman-handoff>") {
			j := i + 1
			// Skip blank lines between </agentman-handoff> and the user text.
			for j < len(lines) && strings.TrimSpace(lines[j]) == "" {
				j++
			}
			// Skip the user text paragraph immediately after </agentman-handoff>.
			for j < len(lines) {
				t := strings.TrimSpace(lines[j])
				if t == "" || strings.HasPrefix(lines[j], "▸") || !strings.HasPrefix(lines[j], " ") ||
					isAntigravitySpinner(t) {
					return j
				}
				j++
			}
			return len(lines)
		}
	}
	return -1
}

func compactNonSpace(text string) string {
	if text == "" {
		return ""
	}
	var b strings.Builder
	b.Grow(len(text))
	for i := 0; i < len(text); i++ {
		c := text[i]
		if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
			continue
		}
		b.WriteByte(c)
	}
	return b.String()
}

// antigravityArtifactNotice is the line agy right-aligns above the prompt
// while artifacts wait for review: "1 artifact · /artifact to review".
var antigravityArtifactNotice = regexp.MustCompile(`^\d+ artifacts? · /artifact to review$`)

// dropAntigravityFooter removes everything from the composer down: its rules,
// the prompt line, any running-subagent or task rows beneath it, and the
// status line.
//
// The composer is the last line opening with ">" that has a rule directly
// above it and another rule below it; an echoed prompt has the first but
// never the second. Without a composer in view — a panel open over it — only
// the bottom rows are dropped, as before.
func dropAntigravityFooter(lines []string) []string {
	for i := len(lines) - 1; i > 0; i-- {
		if lines[i] != ">" && !strings.HasPrefix(lines[i], "> ") {
			continue
		}
		if !isAntigravityRule(strings.TrimSpace(lines[i-1])) || strings.HasPrefix(lines[i-1], " ") {
			continue
		}
		for _, below := range lines[i+1:] {
			if isAntigravityRule(strings.TrimSpace(below)) && !strings.HasPrefix(below, " ") {
				return lines[:i-1]
			}
		}
	}
	end := len(lines)
	for end > 0 {
		trimmed := strings.TrimSpace(lines[end-1])
		if trimmed == "" || trimmed == ">" || isAntigravityRule(trimmed) ||
			strings.Contains(trimmed, "esc to cancel") ||
			strings.Contains(trimmed, "? for shortcuts") {
			end--
			continue
		}
		break
	}
	return lines[:end]
}

// isAntigravityRule reports a horizontal rule drawn by the interface.
//
// Only an unindented full-width one. A rule inside the reply is indented with
// everything else and is the agent's own markdown, which belongs in the text.
func isAntigravityRule(trimmed string) bool {
	if len(trimmed) < 8 {
		return false
	}
	for _, r := range trimmed {
		if r != '─' {
			return false
		}
	}
	return true
}

// isAntigravitySpinner reports the in-progress line ("⣷ Generating…").
func isAntigravitySpinner(trimmed string) bool {
	if trimmed == "" {
		return false
	}
	first := []rune(trimmed)[0]
	return first >= '⠀' && first <= '⣿'
}
