// Package question detects the approval prompts agent CLIs show when they
// need a decision from the user.
//
// This is the state that matters most and the one hooks cannot see. Claude
// Code fires no Notification hook for a permission prompt, and its session
// registry still reports the session as "idle" while it sits blocked — from
// the outside, an agent waiting on a decision looks identical to one that has
// finished. The only place the truth exists is the terminal itself.
//
// So detection reads the pane. That has a real cost — it means only sessions
// launched through the tmux wrapper can be answered remotely — but it is the
// difference between a phone that tells you an agent is stuck and one that
// lets you unstick it.
package question

import (
	"regexp"
	"slices"
	"strconv"
	"strings"
)

// Question is a pending decision an agent is blocked on.
type Question struct {
	// Prompt is the question itself, e.g. "Do you want to proceed?".
	Prompt string `json:"prompt"`
	// Title names what is being asked about, e.g. "Bash command".
	Title string `json:"title,omitempty"`
	// Detail is the substance — the command, the file, the diff summary.
	Detail string `json:"detail,omitempty"`
	// Options are the choices, in the order shown.
	Options []Option `json:"options"`
	// Multiple means the menu uses checkboxes and accepts several choices.
	Multiple bool `json:"multiple,omitempty"`
	// Custom means Claude drew its synthetic "Type something" choice. That
	// row is intentionally not exposed as a normal option; the app renders a
	// text box instead.
	Custom bool `json:"custom,omitempty"`
	// Steps are the questions of Claude's multi-question form, from its tab
	// strip ("←  ☐ Colour  ☒ Size  ✔ Submit  →"), each with whether it is
	// answered. Step is the one on screen, from 1, and one past the last for
	// the form's review; zero when it can't be told (the strip's plain text
	// does not mark the current tab; the source finds it in the transcript).
	Steps []Step `json:"steps,omitempty"`
	Step  int    `json:"step,omitempty"`
	// ReviewStep means the form has a review after its last question, as
	// Claude's does (its Submit tab); Antigravity's submits from the last.
	ReviewStep bool `json:"reviewStep,omitempty"`
	// Closable means Esc closes it without an answer, which for a question
	// the agent asked (not a permission prompt, where Esc says no) leaves the
	// agent waiting for a message instead.
	Closable bool `json:"-"`

	// The remaining fields describe Claude's terminal layout. They are used to
	// complete a multi-select form atomically, but are not part of the wire
	// protocol sent to the app.
	CustomKey     string `json:"-"`
	CustomChecked bool   `json:"-"`
	ChoiceCount   int    `json:"-"`
	FocusIndex    int    `json:"-"`
	CustomIndex   int    `json:"-"`
	SubmitFocused bool   `json:"-"`
	// AdvanceWithTab means this question belongs to Claude's multi-question
	// tab strip. Selecting a single option records it but does not leave the
	// screen; Tab is the separate operation that advances to the next question.
	AdvanceWithTab bool `json:"-"`
	// PreviewLayout means numeric shortcuts are not accepted. The option must
	// be focused with arrows and selected with Enter before any tab advance.
	PreviewLayout bool `json:"-"`
	// WorkspaceTrust is Claude's unnumbered first-run folder confirmation.
	WorkspaceTrust bool `json:"-"`
	// Dialog is one of Claude Code's own dialogs rather than a question from
	// the agent. Its one answer, DialogCloseKey, is Esc.
	Dialog bool `json:"-"`
	// AmendWithTab means Claude's footer offers "Tab to amend": Tab on the
	// focused choice opens a line for a note to send with it, which is how a
	// permission prompt's "No" becomes "No, and tell Claude what to do
	// differently".
	AmendWithTab bool `json:"-"`
}

// Step is one question of a multi-question form.
type Step struct {
	Title    string `json:"title"`
	Answered bool   `json:"answered,omitempty"`
}

// parseSteps reads Claude's tab strip: an arrow either side, a box before
// each question (☐ unanswered, ☒ or ☑ answered) and ✔ before Submit. Nil for
// any other line, and for a form of one question, which has nothing to move
// between.
func parseSteps(line string) []Step {
	line = strings.TrimSpace(line)
	if !strings.HasPrefix(line, "←") || !strings.HasSuffix(line, "→") {
		return nil
	}
	runes := []rune(strings.TrimSpace(strings.TrimSuffix(strings.TrimPrefix(line, "←"), "→")))
	const marks = "☐☒☑✔"
	var steps []Step
	for i := 0; i < len(runes); {
		mark := runes[i]
		if !strings.ContainsRune(marks, mark) {
			i++
			continue
		}
		j := i + 1
		for j < len(runes) && !strings.ContainsRune(marks, runes[j]) {
			j++
		}
		if title := strings.TrimSpace(string(runes[i+1 : j])); mark != '✔' && title != "" {
			steps = append(steps, Step{Title: title, Answered: mark != '☐'})
		}
		i = j
	}
	if len(steps) < 2 {
		return nil
	}
	return steps
}

// CurrentStep is which of a form's questions is on screen, read from a
// capture with its colours (tmux capture-pane -e): Claude draws the current
// tab of its strip on a background, which plain text loses. From 1; one
// past the last when Submit is the current tab; zero when there is no strip
// or no tab is marked.
func CurrentStep(styled string) int {
	for _, line := range strings.Split(styled, "\n") {
		plain, marked := unstyle(line)
		text := strings.TrimSpace(string(plain))
		if !strings.HasPrefix(text, "←") || !strings.HasSuffix(text, "→") {
			continue
		}
		const marks = "☐☒☑✔"
		tab := 0
		for i := 0; i < len(plain); {
			if !strings.ContainsRune(marks, plain[i]) {
				i++
				continue
			}
			j := i + 1
			for j < len(plain) && !strings.ContainsRune(marks, plain[j]) && plain[j] != '→' {
				j++
			}
			tab++
			for k := i + 1; k < j; k++ {
				if marked[k] && plain[k] != ' ' {
					return tab
				}
			}
			i = j
		}
		return 0
	}
	return 0
}

// unstyle takes the escape sequences out of a captured line, saying of each
// character left whether it was drawn on a background (or reversed).
func unstyle(line string) (plain []rune, marked []bool) {
	runes := []rune(line)
	on := false
	for i := 0; i < len(runes); i++ {
		if runes[i] != '\x1b' {
			plain = append(plain, runes[i])
			marked = append(marked, on)
			continue
		}
		if i+1 >= len(runes) {
			break
		}
		if runes[i+1] != '[' {
			// Not a control sequence: OSC runs to BEL or ST; others are one
			// more character.
			if runes[i+1] == ']' {
				for i += 2; i < len(runes) && runes[i] != '\a' && !(runes[i] == '\x1b' && i+1 < len(runes) && runes[i+1] == '\\'); i++ {
				}
				if i < len(runes) && runes[i] == '\x1b' {
					i++
				}
			} else {
				i++
			}
			continue
		}
		end := i + 2
		for end < len(runes) && (runes[end] < 0x40 || runes[end] > 0x7e) {
			end++
		}
		if end < len(runes) && runes[end] == 'm' {
			on = backgroundAfter(on, string(runes[i+2:end]))
		}
		i = end
	}
	return plain, marked
}

// backgroundAfter is whether text is on a background after one SGR sequence.
func backgroundAfter(on bool, params string) bool {
	fields := strings.Split(params, ";")
	for i := 0; i < len(fields); i++ {
		switch code := fields[i]; code {
		case "", "0", "49", "27":
			on = false
		case "7":
			on = true
		case "38", "48", "58":
			if code == "48" {
				on = true
			}
			// A colour's own numbers follow: 5;n or 2;r;g;b.
			if i+1 < len(fields) {
				switch fields[i+1] {
				case "5":
					i += 2
				case "2":
					i += 4
				}
			}
		default:
			if n, err := strconv.Atoi(code); err == nil && (n >= 40 && n <= 47 || n >= 100 && n <= 107) {
				on = true
			}
		}
	}
	return on
}

// Option is one selectable answer.
type Option struct {
	// Key is what to send to choose this option — the digit shown beside it.
	Key string `json:"key"`
	// Label is the human text of the choice.
	Label string `json:"label"`
	// Description is the explanatory subtext rendered beneath or beside the
	// label. It is display-only and is never typed back into the terminal.
	Description string `json:"description,omitempty"`
	// Preview is the side panel Claude renders for the highlighted option.
	Preview string `json:"preview,omitempty"`
	// Selected marks the option the TUI currently has highlighted.
	Selected bool `json:"selected,omitempty"`
	// Checked is independent of keyboard focus in a multi-select menu.
	Checked bool `json:"checked,omitempty"`
}

// optionLine matches " ❯ 1. Yes", "   2. No", or Claude's compact
// multi-select form " ❯ 1.[ ]Choice", capturing the marker, digit, and label.
//
// The marker set is deliberately wide because each CLI picked a different
// glyph: Claude Code uses ❯ (U+276F) and Codex uses › (U+203A). Missing one
// is not a cosmetic failure — an unmatched marker line stops being an option
// and gets read as the question instead, which is exactly what happened to
// Codex's first choice before › was added here.
var optionLine = regexp.MustCompile(`^\s*([❯›>»▸▶→*]?)\s*(\d+)[.)]\s*(.*\S)\s*$`)

// checkboxLabel extracts Claude's multi-select prefix. Claude has used both
// tick and cross glyphs between releases, so any non-space mark means checked.
var checkboxLabel = regexp.MustCompile(`^\[\s*([^\]\s]?)\s*\]\s*(.*\S)\s*$`)

// formControl is the submit row below Claude's multi-select choices. It can
// receive keyboard focus, in which case no numbered row carries the marker.
var formControl = regexp.MustCompile(`(?i)^\s*([❯›>»▸▶→*]?)\s*(?:next|submit)\s*$`)

// footerLine matches the key-hint lines under a menu, which end the block.
//
// These hints are part of the protocol even though they look like decoration:
// they distinguish a live menu from a numbered list in ordinary transcript
// text. Claude's AskUserQuestion footer starts with "Enter to select", while
// Codex's multi-question form can start with Enter, arrows, Tab, Ctrl, or an
// option-position hint depending on its width and focus.
var footerLine = regexp.MustCompile(`(?i)^\s*(?:enter (?:to|submit\b|continue\b)|esc (?:to|quit\b)|press |↑/↓|←/→|tab (?:to|or)|ctrl\s*\+|option \d+/\d+)`)

// taskChrome matches the rows Claude Code paints beneath a live control: its
// task list, and the tick/box glyphs of the entries under it.
//
// These sit below the footer, so they are chrome drawn around the menu rather
// than evidence the menu was answered and scrolled past. Only ever accepted
// once a footer has already established that this control is live, which is
// what keeps the guard against numbered prose intact.
var taskChrome = regexp.MustCompile(`^\s*(?:\d+\s+tasks?\b|[✔✓✗☐☒◻◼▪·]\s+\S)`)

// footerContinuation matches the second physical line of a wrapped hint row.
// It is deliberately only accepted after footerLine has established that this
// is a live control. Accepting one of these fragments by itself would weaken
// the guard that keeps numbered prose from becoming remotely answerable.
var footerContinuation = regexp.MustCompile(`(?i)(?:esc to cancel|ctrl\s*\+\S+\s+to|switch questions|\bin vim\b|n to add notes|tab/arrow keys)`)

// moreAbove is the note Claude Code draws under a form taller than its
// terminal ("↑ 3 more lines"): the form's top, its tabs and the start of the
// question, is off screen, while the options under it are all there. A note
// that more is below ("↓") is not accepted: options could be hidden there.
var moreAbove = regexp.MustCompile(`^\s*↑\s*\d+\s+more\s+lines?\s*$`)

// bareChatLine is Claude's conversation escape hatch in the side-by-side
// preview layout. Other layouts number the same row, so both shapes need to be
// excluded from answer options and from option descriptions.
var bareChatLine = regexp.MustCompile(`(?i)^\s*(?:[❯›>»▸▶→*]\s*)?chat about this\.?\s*$`)

// progressLine is UI chrome above a multi-question prompt. Treating it as a
// context boundary prevents the previous transcript from being folded into a
// newly displayed Codex question when the form advances from question 1 to 2.
var progressLine = regexp.MustCompile(`(?i)^\s*(?:questions?\s+)?\d+\s*(?:/|of)\s*\d+(?:\s*\([^)]*\))?\s*$|^\s*(?:•\s*)?queued follow-up inputs\s*$`)

var codexQueuedCount = regexp.MustCompile(`^\?\s*[1-3]\s+questions?(?:\s*·\s*[0-9hms ]+)?$`)

// CodexQueued reports the current Codex TUI's collapsed async question tray.
// Only this exact bottom-of-pane control authorizes revealing the question;
// arbitrary transcript text must never trigger a synthetic terminal key.
func CodexQueued(pane string) bool {
	lines := strings.Split(strings.TrimSpace(pane), "\n")
	if len(lines) > 12 {
		lines = lines[len(lines)-12:]
	}
	for i := range lines {
		if strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(lines[i]), "•")) != "Queued follow-up inputs" {
			continue
		}
		for j := i + 1; j < len(lines) && j <= i+4; j++ {
			if !codexQueuedCount.MatchString(strings.TrimSpace(lines[j])) {
				continue
			}
			for k := j + 1; k < len(lines) && k <= j+3; k++ {
				if strings.EqualFold(strings.TrimSpace(lines[k]), "shift+← to answer") {
					return true
				}
			}
		}
	}
	return false
}

// inputLine matches the TUI's own input box, which sits above the transcript
// and has nothing to do with the question. Without this the walk upward for
// context runs straight into whatever the user last typed and reports it as
// the question's heading.
var inputLine = regexp.MustCompile(`^\s*[❯›>]\s`)

// countdown is the time left on a prompt that settles itself: "in 1:35".
var countdown = regexp.MustCompile(`\bin \d{1,2}:\d{2}\b`)

// maxScan bounds how much of a pane is examined. A prompt is always at the
// bottom, so there is no reason to walk a long scrollback.
const maxScan = 40

// Detect finds a pending question in captured pane text, if there is one.
//
// Returns nil when the agent is not waiting on anything, which is the common
// case — this runs on every discovery sweep for every tmux-backed session.
func Detect(pane string) *Question {
	lines := strings.Split(strings.TrimRight(pane, "\n"), "\n")
	if len(lines) > maxScan {
		lines = lines[len(lines)-maxScan:]
	}
	if trust := detectWorkspaceTrust(lines); trust != nil {
		return trust
	}
	if menu := detectMenu(lines); menu != nil {
		describeCodexTrust(menu)
		return menu
	}
	return detectClaudeDialog(lines)
}

// codexTrustQuestion opens the paragraph of Codex's prompt to trust a folder
// it has not run in, which sits under the folder's path.
const codexTrustQuestion = "Trust this folder?"

// describeCodexTrust names Codex's folder trust prompt for what it asks. Its
// paragraph wraps onto several lines over the options, so the menu took its
// last line for the question and the rest for detail; the whole paragraph
// is the question, and the folder is what it is about.
func describeCodexTrust(q *Question) {
	text := q.Detail + "\n" + q.Prompt
	at := strings.Index(text, codexTrustQuestion)
	if at < 0 || !slices.ContainsFunc(q.Options, func(o Option) bool { return o.Label == "Trust and continue" }) {
		return
	}
	var folder string
	for line := range strings.SplitSeq(text[:at], "\n") {
		if line = strings.TrimSpace(line); strings.HasPrefix(line, "/") {
			folder = line
		}
	}
	q.Title = "Folder access"
	q.Prompt = strings.Join(strings.Fields(text[at:]), " ")
	q.Detail = folder
}

// detectMenu reads a numbered menu: permission prompts, AskUserQuestion and
// Codex's approvals.
func detectMenu(lines []string) *Question {
	previewColumn := findPreviewColumn(lines)
	advanceWithTab := strings.Contains(
		strings.ToLower(strings.Join(strings.Fields(strings.Join(lines, " ")), " ")),
		"tab to switch questions",
	)

	// Find the last run of numbered options, allowing wrapped row text between
	// them. Scanning from the bottom matters: a transcript can contain older
	// menus, and only the one at the end is still awaiting an answer.
	last := -1
	for i := len(lines) - 1; i >= 0; i-- {
		if optionLine.MatchString(menuColumn(lines[i], previewColumn)) {
			last = i
			break
		}
	}
	if last == -1 {
		return nil
	}

	// Anything after the options other than wrapped option text, blanks, or a
	// key-hint footer means this menu is already resolved and scrolled past.
	// Requiring a footer is intentional: accepting an indented numbered list at
	// the end of an assistant response would let the phone type a digit into the
	// normal prompt.
	footerSeen := false
	amendWithTab := false
	clippedAbove := false
	for _, line := range lines[last+1:] {
		if strings.Contains(strings.ToLower(line), "tab to amend") {
			amendWithTab = true
		}
		menuLine := menuColumn(line, previewColumn)
		trimmed := strings.TrimSpace(menuLine)
		if trimmed == "" || isRule(trimmed) {
			continue
		}
		if bareChatLine.MatchString(menuLine) {
			continue
		}
		if !footerSeen && moreAbove.MatchString(menuLine) {
			clippedAbove = true
			continue
		}
		if footerLine.MatchString(line) {
			footerSeen = true
			continue
		}
		if footerSeen && footerContinuation.MatchString(line) {
			continue
		}
		if footerSeen && taskChrome.MatchString(menuLine) {
			continue
		}
		if !footerSeen && (formControl.MatchString(menuLine) ||
			isOptionContinuation(menuLine, 2)) {
			continue
		}
		return nil
	}
	type paneOption struct {
		line        int
		key         string
		label       string
		description string
		focused     bool
		checkbox    bool
		checked     bool
		numberCol   int
	}

	lastMatch := optionLine.FindStringSubmatch(menuColumn(lines[last], previewColumn))
	expected, err := strconv.Atoi(lastMatch[2])
	if err != nil || expected < 1 {
		return nil
	}

	first := last
	var rawOptions []paneOption
	blanks := 0
	for i := last; i >= 0; i-- {
		menuLine := menuColumn(lines[i], previewColumn)
		match := optionLine.FindStringSubmatch(menuLine)
		if match == nil {
			// Claude 2.1.289 leaves a blank line after a choice that wraps,
			// such as "Yes, and always allow access to <folder>". One blank
			// line inside the run is layout, while an earlier key is still
			// due; two in a row end the menu.
			if strings.TrimSpace(menuLine) == "" {
				blanks++
				if blanks == 1 && expected > 0 && len(rawOptions) > 0 {
					continue
				}
				break
			}
			blanks = 0
			// Codex renders descriptions in a second column and wraps them
			// onto indented lines in narrow panes. Claude can likewise wrap
			// long labels/descriptions. They belong to the option immediately
			// above them, not to the question context.
			continuationColumn := 2
			if len(rawOptions) > 0 {
				continuationColumn = rawOptions[0].numberCol
			}
			if formControl.MatchString(menuLine) ||
				isOptionContinuation(menuLine, continuationColumn) {
				continue
			}
			// AskUserQuestion draws a separator before its synthetic "Chat
			// about this" row. Cross separators only while an earlier numbered
			// key is still expected; consecutive keys prevent us from walking
			// into an unrelated menu above the rule.
			if isRule(strings.TrimSpace(menuLine)) && expected > 0 && len(rawOptions) > 0 {
				continue
			}
			break
		}
		blanks = 0
		keyNumber, err := strconv.Atoi(match[2])
		if err != nil || keyNumber != expected {
			break
		}
		expected--
		label, description, checkbox, checked := parseOptionLabel(match[3])
		first = i
		rawOptions = append([]paneOption{{
			line:        i,
			key:         match[2],
			label:       label,
			description: description,
			focused:     match[1] != "",
			checkbox:    checkbox,
			checked:     checked,
			numberCol:   optionNumberColumn(menuLine),
		}}, rawOptions...)
	}
	if expected != 0 {
		// The top of a long form fell outside the bounded capture. Returning a
		// partial menu would make its numeric keys unsafe to answer remotely.
		return nil
	}
	for i := range rawOptions {
		end := len(lines)
		if i+1 < len(rawOptions) {
			end = rawOptions[i+1].line
		}
		continuation := optionContinuationText(
			lines, rawOptions[i].line+1, end, previewColumn, rawOptions[i].numberCol,
		)
		if continuation != "" {
			if rawOptions[i].description != "" {
				rawOptions[i].description += " " + continuation
			} else {
				rawOptions[i].description = continuation
			}
		}
	}

	// Next/Submit can sit before a later numbered "Chat about this" row, so it
	// must be found across the whole menu rather than only below the last key.
	// Claude also retains an option marker when Next is focused; SubmitFocused
	// therefore takes precedence over that stale marker below.
	submitLine := -1
	submitFocused := false
	for i := first; i < len(lines); i++ {
		if footerLine.MatchString(lines[i]) {
			break
		}
		if match := formControl.FindStringSubmatch(menuColumn(lines[i], previewColumn)); match != nil {
			submitLine = i
			submitFocused = match[1] != ""
		}
	}

	// Once text has been entered, Claude replaces "Type something" with the
	// user's text. In the captured checkbox layout it remains identifiable as
	// the last checkbox before Next, followed by the numbered chat escape row.
	customLine := -1
	codexFollowUp := false
	for i := first - 1; i >= 0 && i >= first-12; i-- {
		if progressLine.MatchString(lines[i]) && strings.Contains(strings.ToLower(lines[i]), "queued follow-up inputs") {
			codexFollowUp = true
			break
		}
		if inputLine.MatchString(lines[i]) {
			break
		}
	}
	chatAfterSubmit := false
	for _, raw := range rawOptions {
		if isCustomOption(raw.label) || codexFollowUp && strings.EqualFold(strings.TrimSpace(raw.label), "Other") {
			customLine = raw.line
		}
		if submitLine >= 0 && raw.line > submitLine && isChatOption(raw.label) {
			chatAfterSubmit = true
		}
	}
	if customLine < 0 && chatAfterSubmit {
		for _, raw := range rawOptions {
			if raw.checkbox && raw.line < submitLine && raw.line > customLine {
				customLine = raw.line
			}
		}
	}

	q := &Question{
		FocusIndex:     -1,
		CustomIndex:    -1,
		SubmitFocused:  submitFocused,
		AdvanceWithTab: advanceWithTab,
		PreviewLayout:  previewColumn >= 0,
		AmendWithTab:   amendWithTab,
	}
	visiblePreview := previewPanelText(lines, previewColumn)
	focusedOptions := 0
	for _, raw := range rawOptions {
		if isChatOption(raw.label) {
			// Claude's single-select form adds this action below a divider.
			// It opens a conversation; it is not an answer to the question.
			continue
		}
		if raw.focused {
			focusedOptions++
		}

		choiceIndex := q.ChoiceCount
		q.ChoiceCount++
		if raw.focused && !submitFocused {
			q.FocusIndex = choiceIndex
		}
		if raw.checkbox {
			q.Multiple = true
		}
		if raw.line == customLine {
			q.Custom = true
			q.CustomKey = raw.key
			q.CustomChecked = raw.checked
			q.CustomIndex = choiceIndex
			continue
		}
		optionPreview := ""
		if raw.focused {
			optionPreview = visiblePreview
		}
		q.Options = append(q.Options, Option{
			Key:         raw.key,
			Label:       raw.label,
			Description: raw.description,
			Preview:     optionPreview,
			Selected:    raw.focused && !submitFocused,
			Checked:     raw.checked,
		})
	}

	// A single numbered line is far more likely to be prose ("1. install it")
	// than a menu. Requiring a real choice keeps false positives out.
	if len(q.Options) < 2 {
		return nil
	}
	// Both supported TUIs draw exactly one active selection. Requiring that
	// marker prevents an assistant response ending in an ordinary numbered
	// list from becoming a fake approval card whose digit is typed into the
	// next prompt.
	if submitFocused {
		// Claude 2.1.220 leaves one stale option marker drawn while also marking
		// Next. More than one option marker is still an invalid/ambiguous menu.
		if focusedOptions > 1 {
			return nil
		}
	} else if focusedOptions != 1 {
		return nil
	}

	// The question is the nearest non-empty line above the options; the title
	// and detail are what sits above that, up to a rule or a blank run.
	// Kept short on purpose: a menu's heading and detail sit directly above it,
	// so walking further only risks dragging in unrelated transcript.
	var context []string
	bounded := false
	// Whether every line of text gathered sits behind Claude's bar.
	allBarred := true
	for i := first - 1; i >= 0 && len(context) < 14; i-- {
		trimmed := strings.TrimSpace(lines[i])
		// Claude 2.1.322 sets a long question in a form behind a bar, one a
		// line. A box has one on both sides; this has it on the left only.
		barredLine := false
		if rest, barred := strings.CutPrefix(trimmed, "│"); barred && !strings.HasSuffix(rest, "│") {
			trimmed = strings.TrimSpace(rest)
			barredLine = true
		}
		if progressLine.MatchString(lines[i]) {
			break
		}
		if isRule(trimmed) {
			// A rule means the CLI drew a box around this question, so
			// everything gathered belongs to it.
			bounded = true
			break
		}
		if inputLine.MatchString(lines[i]) {
			break
		}
		// Claude 2.1.289 sets the command apart inside its box with dashed
		// rules (╌) and no blank lines. They separate the question from the
		// detail exactly as a blank line does, and are not text.
		if trimmed == "" || isInnerRule(trimmed) {
			if len(context) > 0 && context[len(context)-1] != "" {
				context = append(context, "")
			}
			continue
		}
		// Claude's advice about its own settings ("Tip: auto mode handles
		// these prompts for you") is not part of what is being decided.
		if strings.HasPrefix(trimmed, "Tip: ") {
			continue
		}
		// Claude Code counts down on a prompt it will settle by itself if
		// nobody answers ("will automatically block this request in 1:35").
		// Read with the clock, each second was a new question: a fresh card
		// and notification, and an answer turned away as no longer on screen.
		if strings.Contains(trimmed, "automatically") {
			trimmed = countdown.ReplaceAllString(trimmed, "soon")
		}
		if !barredLine {
			allBarred = false
		}
		context = append(context, trimmed)
	}
	// A Claude form whose top is off screen (2.1.331 on an 80×24 pane, which
	// is what a session nobody has open in a terminal is): no rule is left
	// above the question, only the rest of it, behind its bar. That is the
	// question, cut short, rather than the one line an unruled Codex menu
	// would give.
	clippedForm := clippedAbove && !bounded && len(context) > 0 && allBarred
	// context is bottom-up. The question is the complete contiguous text block
	// immediately above the options, not just its last physical terminal line.
	// Claude wraps long questions at the pane width and places a blank between
	// that block and both the option list and any title/detail above it.
	promptLines := context
	if !bounded && !clippedForm && len(promptLines) > 1 {
		// Codex does not rule off its menus. Preserve its established behavior:
		// the nearest line is the prompt and adjacent usage/chrome text is detail.
		promptLines = promptLines[:1]
	} else if separator := slices.Index(context, ""); separator >= 0 {
		promptLines = context[:separator]
	}
	if len(promptLines) > 0 {
		prompt := append([]string(nil), promptLines...)
		slices.Reverse(prompt)
		q.Prompt = strings.Join(prompt, " ")
		if clippedForm {
			q.Prompt = "… " + q.Prompt
		}
	}
	if len(context) > len(promptLines) {
		rest := context[len(promptLines):]
		// Trim leading/trailing blanks left by the walk.
		for len(rest) > 0 && rest[0] == "" {
			rest = rest[1:]
		}
		for len(rest) > 0 && rest[len(rest)-1] == "" {
			rest = rest[:len(rest)-1]
		}
		if len(rest) > 0 {
			// Copy before reversing: the original bottom-up context is also used
			// below to recognize Claude's footerless review confirmation.
			body := append([]string(nil), rest...)
			// Only claim a heading when the block was actually delimited.
			// Claude Code rules off its prompts, so the topmost line really is
			// a title ("Bash command"); Codex does not, so the same guess
			// there promotes an unrelated line of transcript into a heading.
			if bounded {
				q.Title = cleanTitle(rest[len(rest)-1])
				q.Steps = parseSteps(rest[len(rest)-1])
				q.ReviewStep = q.Steps != nil
				body = append([]string(nil), rest[:len(rest)-1]...)
			}
			// Restore top-down order for the detail.
			for i, j := 0, len(body)-1; i < j; i, j = i+1, j-1 {
				body[i], body[j] = body[j], body[i]
			}
			q.Detail = strings.TrimSpace(strings.Join(body, "\n"))
		}
	}
	if q.Prompt == "" {
		q.Prompt = "The agent needs a decision"
	}
	if isReviewOptions(q.Options) {
		populateReviewContext(q, lines, first)
	}
	// Claude's final AskUserQuestion review deliberately omits the normal
	// "Enter to select" hint. Its exact title, prompt, and two confirmation
	// labels form an equally strong live-control signature. Every other menu
	// still requires a footer so numbered prose cannot become remotely
	// answerable.
	if !footerSeen && !isReviewConfirmation(q) {
		return nil
	}
	return q
}

// Claude's first-run workspace prompt has arrow-key choices instead of the
// numbered options used by its other approval menus.
func detectWorkspaceTrust(lines []string) *Question {
	end := len(lines) - 1
	for end >= 0 && strings.TrimSpace(lines[end]) == "" {
		end--
	}
	if end < 0 || strings.TrimSpace(lines[end]) != "Enter to confirm · Esc to cancel" {
		return nil
	}
	var path string
	no, yes := false, false
	focus := -1
	for index, line := range lines[:end] {
		trimmed := strings.TrimSpace(line)
		if trimmed == "Accessing workspace:" {
			for next := index + 1; next < end; next++ {
				if value := strings.TrimSpace(lines[next]); value != "" {
					path = value
					break
				}
			}
		}
		switch trimmed {
		case "No, exit", "❯ No, exit":
			no = true
			if strings.HasPrefix(trimmed, "❯") {
				focus = 0
			}
		case "Yes, I trust this folder", "❯ Yes, I trust this folder":
			yes = true
			if strings.HasPrefix(trimmed, "❯") {
				focus = 1
			}
		}
	}
	if !strings.HasPrefix(path, "/") || !no || !yes || focus < 0 ||
		!strings.Contains(strings.Join(lines[:end], "\n"), "Quick safety check: Is this a project you created or one you trust?") {
		return nil
	}
	return &Question{
		Title: "Workspace trust", Prompt: "Do you trust this folder?", Detail: path,
		Options: []Option{
			{Key: "no", Label: "No, exit", Selected: focus == 0},
			{Key: "yes", Label: "Yes, I trust this folder", Selected: focus == 1},
		},
		FocusIndex: focus, WorkspaceTrust: true,
	}
}

// DialogCloseKey is the one answer to a Claude Code dialog: close it.
const DialogCloseKey = "close"

// dialogFooter is the key-hint row that closes a Claude Code dialog. Esc is
// the one key every one of them offers, and the only one the phone presses.
var dialogFooter = regexp.MustCompile(`(?i)\besc to (?:cancel|close|exit|dismiss|go back)\b`)

// detectClaudeDialog reads a dialog Claude Code opens of its own accord, such
// as "Teach auto mode about your environment?" after a turn ends. It is not a
// question from the agent, but it blocks the session the same way: Claude
// reports it as waiting on a "dialog open", and keys sent to the session go
// to the dialog, Enter included, whose footer offers "Enter to continue". Shown as a question, the
// phone can say what is open and close it, and a message from the phone is
// refused rather than typed into it.
//
// Claude draws these in a box under a ▔ rule, ending in a footer that offers
// Esc. A numbered menu in that box is detectMenu's to read, so one it turned
// down is not offered here either: Esc on a permission prompt is a refusal,
// not a way to close something.
func detectClaudeDialog(lines []string) *Question {
	end := len(lines) - 1
	for end >= 0 && strings.TrimSpace(lines[end]) == "" {
		end--
	}
	if end < 0 || !dialogFooter.MatchString(lines[end]) {
		return nil
	}
	top := -1
	for i := end - 1; i >= 0; i-- {
		if isDialogRule(strings.TrimSpace(lines[i])) {
			top = i
			break
		}
	}
	if top < 0 {
		return nil
	}
	// The title is the box's first line. Its text is the paragraphs set at the
	// title's indent; the rows after them are the dialog's own controls, which
	// only make sense at the keyboard.
	title, indent := "", 0
	var paragraphs []string
	var paragraph []string
	controls := false
	for _, line := range lines[top+1 : end] {
		if optionLine.MatchString(line) {
			return nil
		}
		trimmed := strings.TrimSpace(line)
		switch {
		case trimmed == "":
			if len(paragraph) > 0 {
				paragraphs = append(paragraphs, strings.Join(paragraph, " "))
				paragraph = nil
			}
		case title == "":
			title, indent = trimmed, leadingColumn(line)
		case controls || leadingColumn(line) != indent || strings.HasPrefix(trimmed, "❯"):
			if !controls && len(paragraph) > 0 {
				paragraphs = append(paragraphs, strings.Join(paragraph, " "))
				paragraph = nil
			}
			controls = true
		default:
			paragraph = append(paragraph, trimmed)
		}
	}
	if len(paragraph) > 0 {
		paragraphs = append(paragraphs, strings.Join(paragraph, " "))
	}
	if title == "" {
		return nil
	}
	return &Question{
		Title:  title,
		Prompt: strings.Join(paragraphs, "\n\n"),
		Options: []Option{{
			Key:         DialogCloseKey,
			Label:       "Close it",
			Description: "Claude Code opened this on your Mac. Closing it is the same as pressing Esc there.",
		}},
		Dialog: true,
	}
}

// isDialogRule reports the ▔ rule Claude Code draws across the top of its
// dialogs.
func isDialogRule(trimmed string) bool {
	if trimmed == "" {
		return false
	}
	for _, r := range trimmed {
		if r != '▔' {
			return false
		}
	}
	return true
}

func isReviewOptions(options []Option) bool {
	return len(options) == 2 &&
		strings.EqualFold(strings.TrimSpace(options[0].Label), "Submit answers") &&
		strings.EqualFold(strings.TrimSpace(options[1].Label), "Cancel")
}

func populateReviewContext(q *Question, lines []string, first int) {
	// Reviews can contain four question/answer pairs and wrapped text, so do
	// not reuse the deliberately short context window used by ordinary menus.
	var context []string
	for i := first - 1; i >= 0; i-- {
		trimmed := strings.TrimSpace(lines[i])
		if progressLine.MatchString(lines[i]) || isRule(trimmed) {
			break
		}
		if trimmed == "" {
			if len(context) > 0 {
				context = append(context, "")
			}
			continue
		}
		context = append(context, trimmed)
	}
	if len(context) == 0 ||
		!strings.EqualFold(strings.TrimSpace(context[0]), "Ready to submit your answers?") {
		return
	}
	q.Prompt = context[0]

	titleIndex := -1
	for i, line := range context {
		if strings.EqualFold(cleanTitle(line), "Review your answers") {
			titleIndex = i
			break
		}
	}
	q.Title = "Review your answers"
	if titleIndex < 0 {
		titleIndex = len(context)
	}
	// The tab strip above the review: every question, and this is the step
	// past the last.
	for _, line := range context[min(titleIndex+1, len(context)):] {
		if steps := parseSteps(line); steps != nil {
			q.Steps = steps
			q.Step = len(steps) + 1
			q.ReviewStep = true
			break
		}
	}
	body := append([]string(nil), context[1:titleIndex]...)
	for len(body) > 0 && body[0] == "" {
		body = body[1:]
	}
	for len(body) > 0 && body[len(body)-1] == "" {
		body = body[:len(body)-1]
	}
	for left, right := 0, len(body)-1; left < right; left, right = left+1, right-1 {
		body[left], body[right] = body[right], body[left]
	}
	q.Detail = strings.TrimSpace(strings.Join(body, "\n"))
}

func isReviewConfirmation(q *Question) bool {
	return isReviewOptions(q.Options) && q.Title == "Review your answers" &&
		strings.EqualFold(strings.TrimSpace(q.Prompt), "Ready to submit your answers?")
}

// isOptionContinuation reports whether a line is wrapped content belonging to
// a menu row. minColumn is the digit column of the adjacent option: Claude's
// checkbox descriptions align at that column (two in the captured layout),
// while single-select and Codex descriptions sit farther right. Using the
// actual row keeps this correct when the pane width or selection marker moves.
func isOptionContinuation(line string, minColumn int) bool {
	if strings.TrimSpace(line) == "" || footerLine.MatchString(line) ||
		footerContinuation.MatchString(line) || bareChatLine.MatchString(line) {
		return false
	}
	return leadingColumn(line) >= minColumn
}

func leadingColumn(line string) int {
	column := 0
	for _, r := range line {
		switch r {
		case ' ':
			column++
		case '\t':
			column += 4
		default:
			return column
		}
	}
	return column
}

// optionNumberColumn returns the display column at which a row's numeric key
// begins. Selection glyphs are runes rather than bytes, so work in runes here.
func optionNumberColumn(line string) int {
	runes := []rune(line)
	column := 0
	for column < len(runes) && (runes[column] == ' ' || runes[column] == '\t') {
		if runes[column] == '\t' {
			column += 4
		} else {
			column++
		}
	}
	// Tabs are not present in either TUI's output. If one ever appears, the
	// visual column above can exceed the rune index, so fall back to the stable
	// two-column minimum rather than indexing beyond the string.
	index := 0
	for index < len(runes) && (runes[index] == ' ' || runes[index] == '\t') {
		index++
	}
	if index < len(runes) && strings.ContainsRune("❯›>»▸▶→*", runes[index]) {
		index++
		column++
		for index < len(runes) && (runes[index] == ' ' || runes[index] == '\t') {
			index++
			column++
		}
	}
	if column < 2 {
		return 2
	}
	return column
}

// findPreviewColumn locates Claude's side-by-side preview panel from its top
// border on a numbered option row. The panel can shift left as notes grow, but
// within any one capture every panel line begins at this same rune column.
func findPreviewColumn(lines []string) int {
	for _, line := range lines {
		byteIndex := strings.Index(line, "┌")
		if byteIndex < 0 || !strings.HasPrefix(line[byteIndex:], "┌─") {
			continue
		}
		column := len([]rune(line[:byteIndex]))
		if optionLine.MatchString(menuColumn(line, column)) {
			return column
		}
	}
	return -1
}

func menuColumn(line string, previewColumn int) string {
	if previewColumn < 0 {
		return line
	}
	runes := []rune(line)
	if len(runes) <= previewColumn {
		return line
	}
	return strings.TrimRight(string(runes[:previewColumn]), " \t")
}

func previewPanelText(lines []string, previewColumn int) string {
	if previewColumn < 0 {
		return ""
	}
	var content []string
	inside := false
	for _, line := range lines {
		runes := []rune(line)
		if len(runes) <= previewColumn {
			continue
		}
		panel := runes[previewColumn:]
		if !inside {
			if len(panel) > 0 && panel[0] == '┌' {
				inside = true
			}
			continue
		}
		if len(panel) == 0 {
			continue
		}
		if panel[0] == '└' {
			break
		}
		if panel[0] != '│' {
			continue
		}
		panel = panel[1:]
		if len(panel) > 0 && panel[len(panel)-1] == '│' {
			panel = panel[:len(panel)-1]
		}
		content = append(content, strings.TrimSpace(string(panel)))
	}
	for len(content) > 0 && content[0] == "" {
		content = content[1:]
	}
	for len(content) > 0 && content[len(content)-1] == "" {
		content = content[:len(content)-1]
	}
	return strings.Join(content, "\n")
}

// isRule reports whether a line is a box-drawing separator.
// isInnerRule reports a dashed rule drawn inside a question's box.
func isInnerRule(trimmed string) bool {
	for _, r := range trimmed {
		if r != '╌' && r != '┄' && r != ' ' {
			return false
		}
	}
	return trimmed != ""
}

func isRule(trimmed string) bool {
	if trimmed == "" {
		return false
	}
	for _, r := range trimmed {
		if r != '─' && r != '━' && r != '-' && r != '═' && r != '·' && r != ' ' {
			return false
		}
	}
	return true
}

func parseOptionLabel(label string) (clean, description string, checkbox, checked bool) {
	label = strings.TrimSpace(label)
	if match := checkboxLabel.FindStringSubmatch(label); match != nil {
		clean, description = splitOptionText(match[2])
		return clean, description, true, strings.TrimSpace(match[1]) != ""
	}
	clean, description = splitOptionText(label)
	// Back on a question of a form already answered, Claude ticks the answer
	// given. The tick says it was chosen; it is not part of the label.
	if rest, ticked := strings.CutSuffix(clean, " ✔"); ticked {
		return strings.TrimSpace(rest), description, false, true
	}
	return clean, description, false, false
}

func optionContinuationText(
	lines []string,
	start, end, previewColumn, minColumn int,
) string {
	var parts []string
	for i := start; i < end; i++ {
		line := menuColumn(lines[i], previewColumn)
		trimmed := strings.TrimSpace(line)
		if trimmed == "" || isRule(trimmed) || footerLine.MatchString(line) ||
			footerContinuation.MatchString(line) || bareChatLine.MatchString(line) ||
			formControl.MatchString(line) || optionLine.MatchString(line) {
			continue
		}
		if isOptionContinuation(line, minColumn) {
			parts = append(parts, strings.Join(strings.Fields(trimmed), " "))
		}
	}
	return strings.Join(parts, " ")
}

func isCustomOption(label string) bool {
	label = strings.TrimSpace(label)
	label = strings.TrimSuffix(label, ".")
	return strings.EqualFold(label, "Type something")
}

func isChatOption(label string) bool {
	label = strings.TrimSpace(label)
	label = strings.TrimSuffix(label, ".")
	return strings.EqualFold(label, "Chat about this")
}

func cleanTitle(title string) string {
	title = strings.TrimSpace(title)
	// The multi-question tab strip keeps a completed mark on a question while
	// the user is still editing it, and plain capture-pane output drops the
	// styling that identifies the active tab. Returning no title is preferable
	// to confidently labelling the current card with the next question's header.
	if strings.Contains(title, "←") && strings.Count(title, "☐")+
		strings.Count(title, "☒")+
		strings.Count(title, "☑") > 1 {
		return ""
	}
	// Multi-question AskUserQuestion renders a tab strip instead of a simple
	// heading. A single unchecked tab can still be cleaned safely.
	if index := strings.IndexRune(title, '☐'); index >= 0 {
		current := strings.TrimSpace(title[index+len("☐"):])
		if end := strings.IndexAny(current, "☐☑☒✔→"); end >= 0 {
			current = current[:end]
		}
		if current = strings.TrimSpace(current); current != "" {
			return current
		}
	}
	return strings.TrimSpace(strings.TrimLeft(title, "←☐☑☒ "))
}

// splitOptionText separates a choice from a description padded onto the same
// line. Codex draws "Keep current model (never show again)   Hide future rate
// limit reminders". Collapsing all the whitespace would fuse the two into one
// run-on, so the run of spaces between them is the boundary, and the label
// stays readable as a button. Two spaces are enough of a signal, since a real
// label never contains a double space.
func splitOptionText(text string) (label, description string) {
	text = strings.TrimSpace(text)
	if idx := strings.Index(text, "  "); idx > 0 {
		label = text[:idx]
		description = text[idx:]
	} else {
		label = text
	}
	// Curly quotes come straight from the TUI; keep them, they are the CLI's
	// own wording and rewriting it would misquote the choice being made.
	return strings.Join(strings.Fields(label), " "), strings.Join(strings.Fields(description), " ")
}
