package manager

import (
	"context"
	"errors"
	"fmt"
	"hash/fnv"
	"maps"
	"regexp"
	"slices"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Noticing an agent that has stopped getting anywhere: one try after another
// failing, nothing for a long while, a context nearly full, or
// a usage limit. This reads transcripts in plain Go and costs no API calls.
//
// Only one thing happens by itself, and only in a folder on Handle: an agent
// repeating a failure is told, once, to stop and try something else.
// Interrupting one, or moving its work to another agent, is offered.

const (
	stuckSweep = time.Minute
	// quietAfter is how long a working agent can say nothing; a command
	// still running gets longer.
	quietAfter        = 20 * time.Minute
	quietCommandAfter = 45 * time.Minute
	// failingRun is how many tries failing in a row count as stuck, and
	// startedTogether how close together steps begin when they are one try.
	failingRun      = 4
	startedTogether = 2 * time.Second
	contextFull     = 92
	stuckMessages   = 40
	// limitRecent is how soon after a limit is mentioned it still matters.
	limitRecent = 30 * time.Minute
	// agentSendTimeout bounds what is sent to an agent under the cards' lock.
	agentSendTimeout = 15 * time.Second
	// readNowTries and readNowEvery are how long an agent that holds messages
	// is given to show one before it's told to read it.
	readNowTries = 8
	readNowEvery = 250 * time.Millisecond
)

const offerStuck = "stuck"

// Why an agent is stuck.
const (
	stuckFailing = "failing"
	stuckQuiet   = "quiet"
	stuckContext = "context"
	stuckLimit   = "limit"
)

const nudgeText = "Your last few steps all failed. Stop, say what you think is actually wrong, and try a different approach."

// oldNudgeText is what it said up to 0.54; threads still hold it.
const oldNudgeText = "You've tried this several times and it keeps failing."

const quietText = "You've been quiet for a while. Where have you got to? If you're stuck, say so."

// stuckFinding is what is wrong with an agent, and what identifies this
// time it happened, so it is raised once.
type stuckFinding struct {
	reason  string
	summary string
	key     string
	// askID is the request it is stuck on, which a nudge is counted against.
	askID string
}

func (m *Manager) watchStuck(ctx context.Context) {
	ticker := time.NewTicker(stuckSweep)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			m.checkStuck(ctx)
		}
	}
}

// checkStuck looks at every agent once, when the user has asked for this.
func (m *Manager) checkStuck(ctx context.Context) {
	m.advanceMissions(ctx)
	settings := m.currentSettings()
	if settings.Autopilot == nil || !m.active() {
		return
	}
	sessions := m.agents.Sessions()
	if settings.Autopilot.Unstick {
		for _, session := range sessions {
			if finding, ok := m.diagnose(ctx, session, m.now()); ok {
				m.actOnStuck(ctx, settings, session, finding)
			}
		}
		maps.DeleteFunc(m.work, func(id string, _ workSeen) bool {
			return !slices.ContainsFunc(sessions, func(session protocol.Session) bool { return session.ID == id })
		})
	}
	m.checkOverlaps(ctx, settings, sessions)
	m.learnFromCorrections(ctx, settings, sessions)
	m.runOvernight(ctx, settings)
}

// diagnose says what is wrong with an agent, if anything. It reports false
// when the agent's thread couldn't be read, which says nothing either way.
func (m *Manager) diagnose(ctx context.Context, session protocol.Session, now time.Time) (stuckFinding, bool) {
	if session.State != protocol.StateBusy {
		// Its silence is counted from when it next works.
		delete(m.work, session.ID)
	}
	if session.State == protocol.StateEnded {
		return stuckFinding{}, true
	}
	if session.ContextPercent >= contextFull {
		return stuckFinding{reason: stuckContext, key: stuckContext,
			summary: fmt.Sprintf("%s has used %d%% of its context and may lose track of its work.", session.Name, session.ContextPercent)}, true
	}
	switch session.State {
	case protocol.StateBusy:
		page := m.tailPage(ctx, session.ID)
		if page == nil {
			return stuckFinding{}, false
		}
		silent := m.silentFor(session, page.Messages, now)
		if finding := failingFinding(session, page.Messages); finding.reason != "" {
			finding.askID = lastTurn(page.Messages).askID
			return finding, true
		}
		limit := quietAfter
		if toolRunning(page.Messages) {
			limit = quietCommandAfter
		}
		if silent > limit {
			return stuckFinding{reason: stuckQuiet, key: fmt.Sprintf("%s|%d", stuckQuiet, now.Add(-silent).UnixMilli()),
				summary: fmt.Sprintf("%s has been quiet for %s.", session.Name, roundDuration(silent))}, true
		}
	case protocol.StateIdle:
		// The agent's own record of running out, not words that sound like it.
		if session.Limit != nil && now.Sub(time.UnixMilli(session.Limit.At)) < limitRecent {
			return stuckFinding{reason: stuckLimit, key: fmt.Sprintf("%s|%d", stuckLimit, session.Limit.At),
				summary: fmt.Sprintf("%s has hit a usage limit.", session.Name)}, true
		}
	}
	return stuckFinding{}, true
}

// tailPage is the end of an agent's thread, or nil when it couldn't be read.
func (m *Manager) tailPage(ctx context.Context, sessionID string) *protocol.Page {
	return m.agents.Request(ctx, protocol.Request{Type: protocol.ReqFetchMessages, SessionID: sessionID, Limit: stuckMessages}).Page
}

func (m *Manager) tailMessages(ctx context.Context, sessionID string) []protocol.Message {
	page := m.tailPage(ctx, sessionID)
	if page == nil {
		return nil
	}
	return page.Messages
}

// failingFinding sees an agent whose last tries all failed. Steps that worked
// are never counted, however alike they look: reading or editing one long file
// in pieces is the same tool and the same path every time.
func failingFinding(session protocol.Session, messages []protocol.Message) stuckFinding {
	var steps []protocol.Message
	for _, message := range messages {
		if message.Role == protocol.RoleUser && message.Tool == nil && !message.IsSidechain && !isOwnMessage(message.Text) {
			// What the user said starts over; a nudge doesn't.
			steps = nil
		}
		// A step still running hasn't failed, and doesn't say the last ones worked.
		if message.Tool != nil && !message.IsSidechain && message.Tool.Status != protocol.ToolRunning {
			steps = append(steps, message)
		}
	}
	// Steps started together are one try, which failed only if they all did.
	tries, first := 0, len(steps)
	for first > 0 {
		start := first - 1
		for at := steps[start].Ts; start > 0 && at != 0 && at-steps[start-1].Ts <= startedTogether.Milliseconds(); {
			start--
		}
		if slices.ContainsFunc(steps[start:first], func(step protocol.Message) bool { return !failed(step) }) {
			break
		}
		tries, first = tries+1, start
	}
	if tries < failingRun {
		return stuckFinding{}
	}
	return stuckFinding{reason: stuckFailing, key: stuckFailing + "|" + steps[first].ID,
		summary: fmt.Sprintf("%s has failed %d times in a row, most recently at %s.", session.Name, tries, stepName(steps[len(steps)-1].Tool))}
}

// turnedDown is how a step reads when a person refused or stopped it.
var turnedDown = regexp.MustCompile(`(?i)^\W*(interrupted\W*$|request interrupted by user|the user doesn['’]t want to|user denied permission|.{0,40}\b(rejected|declined|denied|aborted|cancelled) by (the )?user)`)

// failed reports a step that went wrong by itself. One a person refused or
// stopped shows they are there, not that the agent is stuck.
func failed(step protocol.Message) bool {
	return step.Tool.Status == protocol.ToolError && !turnedDown.MatchString(step.Text)
}

func stepName(tool *protocol.Tool) string {
	if tool.Summary != "" {
		return "`" + clip(tool.Summary, 80) + "`"
	}
	return tool.Name
}

func toolRunning(messages []protocol.Message) bool {
	return slices.ContainsFunc(messages, func(message protocol.Message) bool {
		return message.Tool != nil && message.Tool.Status == protocol.ToolRunning
	})
}

// workSeen is what an agent's thread looked like, and since when it has.
type workSeen struct {
	mark  uint64
	since time.Time
}

// silentFor is how long nothing in an agent's thread has changed, as far as
// the sweeps have seen. A session's LastActivityAt can't say: for Claude it
// moves only when a turn starts or ends, however much is done in between.
func (m *Manager) silentFor(session protocol.Session, messages []protocol.Message, now time.Time) time.Duration {
	hash := fnv.New64a()
	fmt.Fprint(hash, session.LastActivityAt)
	for _, message := range messages {
		fmt.Fprint(hash, "|", message.ID, len(message.Text))
		if message.Tool != nil {
			fmt.Fprint(hash, message.Tool.Status)
		}
	}
	seen, known := m.work[session.ID]
	if mark := hash.Sum64(); !known || seen.mark != mark {
		seen = workSeen{mark: mark, since: now}
		m.work[session.ID] = seen
	}
	return now.Sub(seen.since)
}

// actOnStuck raises a finding once, and takes back a card whose agent has
// got going again.
func (m *Manager) actOnStuck(ctx context.Context, settings protocol.ManagerSettings, session protocol.Session, finding stuckFinding) {
	m.cardMu.Lock()
	defer m.cardMu.Unlock()
	open := m.openOfferLocked(session.ID, offerStuck)
	if finding.reason == "" {
		if open != nil {
			m.settleCardLocked(*open, "It got going again")
		}
		delete(m.stuck, session.ID)
		return
	}
	if m.stuck[session.ID] == finding.key || open != nil {
		return
	}
	// The user is looking at it. Nothing is said over them; it comes up
	// again if they leave and it's still stuck.
	if m.viewed(session.ID) {
		return
	}
	m.stuck[session.ID] = finding.key
	if finding.reason == stuckFailing && trustLevel(settings, session.Cwd) == protocol.TrustHandle && session.Question == nil &&
		readsMidTurn(session) && m.verifies.spendNudge(session.ID, finding.askID) {
		// One it holds may be read too late to be true: the user is told too.
		if read, err := m.nudge(ctx, session); err == nil && read {
			text := finding.summary + " Told it to stop and try something else."
			m.addEntry(protocol.ManagerEntry{Role: "activity", Tool: "unstick", Text: text, SessionID: session.ID})
			m.note(text)
			return
		}
	}
	m.postStuckCardLocked(session, finding)
}

// readsMidTurn reports an agent that reads a message while it works. The
// others keep it until their turn ends, by when it may no longer be true. One
// with a message already waiting has its next word from the user.
func readsMidTurn(session protocol.Session) bool {
	if len(session.Queued) > 0 || session.Inject == protocol.InjectHook {
		return false
	}
	switch session.Kind {
	case protocol.KindClaude, protocol.KindCodex, protocol.KindOpenCode, protocol.KindAntigravity:
		return true
	case protocol.KindKiro:
		// Typed into its terminal it steers the turn; sent through its API it waits.
		return session.Inject == protocol.InjectTmux
	}
	return false
}

// nudge tells an agent to stop and try something else, now, and reports
// whether it reads that while it works. Antigravity holds a message until its
// turn ends unless it's told to read it, which it can't be while it asks
// something or its message box on the Mac has text in it.
func (m *Manager) nudge(ctx context.Context, session protocol.Session) (read bool, err error) {
	ctx, cancel := context.WithTimeout(ctx, agentSendTimeout)
	defer cancel()
	if _, err := m.sendTo(ctx, session, nudgeText); err != nil {
		return false, err
	}
	if session.Kind != protocol.KindAntigravity {
		return readsMidTurn(session), nil
	}
	if len(session.Queued) > 0 {
		return false, nil // sending ours on would send the user's too
	}
	for try := 0; try < readNowTries; try++ {
		if m.agents.Request(ctx, protocol.Request{Type: protocol.ReqSendQueued, SessionID: session.ID}).Status == protocol.StatusDelivered {
			return true, nil
		}
		select {
		case <-ctx.Done():
			return false, nil
		case <-time.After(readNowEvery):
		}
	}
	// Nothing to send on, if it had already been read.
	return !slices.ContainsFunc(m.agents.Sessions(), func(now protocol.Session) bool {
		return now.ID == session.ID && slices.ContainsFunc(now.Queued, isOwnMessage)
	}), nil
}

func (m *Manager) openOfferLocked(sessionID, kind string) *protocol.ManagerEntry {
	for _, entry := range m.conversation.openCards() {
		if entry.Card.Kind == protocol.CardOffer && entry.Card.SessionID == sessionID && entry.Card.Offer["type"] == kind {
			found := entry
			return &found
		}
	}
	return nil
}

func (m *Manager) postStuckCardLocked(session protocol.Session, finding stuckFinding) {
	options := []protocol.QuestionOption{}
	other := "codex"
	if session.Kind == protocol.KindCodex {
		other = "claude"
	}
	switch finding.reason {
	case stuckFailing:
		options = append(options, protocol.QuestionOption{Key: "nudge", Label: "Tell it to try something else"})
	case stuckQuiet:
		options = append(options, protocol.QuestionOption{Key: "ask", Label: "Interrupt it and ask where it's got to"})
	case stuckContext:
		options = append(options, protocol.QuestionOption{Key: "restart", Label: "Start a fresh one from a summary"})
	case stuckLimit:
		options = append(options, protocol.QuestionOption{Key: "handoff", Label: "Hand it to " + agentLabel(launchKinds[other])})
	}
	options = append(options, protocol.QuestionOption{Key: "leave", Label: "Leave it"})
	id := newID()
	card := &protocol.ManagerCard{
		ID: id, Kind: protocol.CardOffer, State: protocol.CardOpen, SessionID: session.ID, AgentName: session.Name,
		Title: finding.summary, Options: options,
		Offer: map[string]string{"type": offerStuck, "reason": finding.reason, "other": other},
	}
	m.addEntry(protocol.ManagerEntry{ID: id, Role: "card", Text: finding.summary, SessionID: session.ID, Card: card})
}

// takeStuckOffer does what the user picked for a stuck agent.
func (m *Manager) takeStuckOffer(ctx context.Context, card *protocol.ManagerCard, option string) (string, error) {
	if option == "leave" {
		return "Left it", nil
	}
	session, live := m.session(card.SessionID)
	if !live {
		return "", errors.New(card.AgentName + " has ended")
	}
	switch option {
	case "nudge":
		read, err := m.nudge(ctx, session)
		if err != nil {
			return "", err
		}
		if !read {
			return "Told it to try something else, which it reads when its turn ends", nil
		}
		return "Told it to try something else", nil
	case "ask":
		sendCtx, cancel := context.WithTimeout(ctx, agentSendTimeout)
		defer cancel()
		m.agents.Request(sendCtx, protocol.Request{Type: protocol.ReqInterrupt, SessionID: session.ID})
		if _, err := m.sendTo(sendCtx, session, quietText); err != nil {
			return "", err
		}
		return "Interrupted it and asked", nil
	case "restart", "handoff":
		kind := kindName(session.Kind)
		if option == "handoff" {
			kind = card.Offer["other"]
		}
		result := runStartAgent(ctx, m, map[string]any{
			"kind": kind, "folder": session.Cwd, "continue_from": session.ID,
			"task": "Carry on with this work where the last agent stopped.",
		})
		if result.isError {
			return "", errors.New(result.text)
		}
		return result.activity, nil
	}
	return "", errors.New("choose one of the options")
}

// kindName is the name start_agent knows an agent kind by.
func kindName(kind protocol.Kind) string {
	for name, known := range launchKinds {
		if known == kind {
			return name
		}
	}
	return "claude"
}
