package parser

import "strings"

const (
	agentmanHandoffOpen  = "<agentman-handoff"
	agentmanHandoffClose = "</agentman-handoff>"
	agentmanRefOpen      = "<referenced_context>\nAttached context from Agentman mentions:"
	agentmanRefTag       = "<referenced_context>"
	agentmanRefClose     = "</referenced_context>"
)

// StripAgentmanWrappers removes Agentman-generated handoff and mention-context
// envelopes from a user prompt (including truncated envelopes clipped by a
// terminal pane or queue preview) so session titles, queued previews, and
// history labels show only the user's own words.
func StripAgentmanWrappers(text string) string {
	trimmed := strings.TrimSpace(text)
	if trimmed == "" {
		return ""
	}
	if !strings.Contains(trimmed, agentmanHandoffOpen) && !strings.Contains(trimmed, agentmanRefTag) {
		return text
	}

	out := trimmed
	// Strip leading <agentman-handoff ...>...</agentman-handoff> (or truncated
	// prefix when a pane cut it off before the closing tag).
	if strings.HasPrefix(out, agentmanHandoffOpen) {
		if end := strings.Index(out, agentmanHandoffClose); end >= 0 {
			out = strings.TrimSpace(out[end+len(agentmanHandoffClose):])
		} else {
			return ""
		}
	}

	// Strip trailing <referenced_context>...</referenced_context> (complete or
	// truncated by pane width).
	if start := strings.LastIndex(out, agentmanRefOpen); start >= 0 {
		tail := out[start+len(agentmanRefOpen):]
		if end := strings.LastIndex(tail, agentmanRefClose); end >= 0 {
			if strings.TrimSpace(tail[end+len(agentmanRefClose):]) == "" {
				out = strings.TrimSpace(out[:start])
			}
		} else {
			out = strings.TrimSpace(out[:start])
		}
	} else if start := strings.LastIndex(out, agentmanRefTag); start >= 0 {
		tail := out[start+len(agentmanRefTag):]
		if strings.Contains(tail, "Attached context from Agentman mentions") ||
			strings.HasPrefix(strings.TrimSpace(tail), "Attached context") ||
			strings.TrimSpace(tail) == "" {
			if end := strings.LastIndex(tail, agentmanRefClose); end >= 0 {
				if strings.TrimSpace(tail[end+len(agentmanRefClose):]) == "" {
					out = strings.TrimSpace(out[:start])
				}
			} else {
				out = strings.TrimSpace(out[:start])
			}
		}
	}
	return out
}
