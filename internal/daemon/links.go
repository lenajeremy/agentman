package daemon

import (
	"encoding/json"
	"os"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Session lineage: which parent session a side chat, fork, or cross-provider
// handoff came from. Kept in links.json so restarts and ended sessions retain
// their relationship. Pane-keyed sessions (such as codex:tmux-%1) are also
// aliased under Kind:NativeID once discovery resolves their native ID.
//
// In-place cross-provider handoffs are additionally tracked as an ordered list
// of thread segments (handoffThread) so the daemon can:
//   - hide superseded predecessor sessions (SupersededBy) so one thread stays
//     one row in the sidebar,
//   - stitch messages from all segments with inline switch dividers, and
//   - send delta-only handoffs when switching back to an earlier provider.

const (
	maxSessionLinks   = 500
	maxHandoffThreads = 200
)

type sessionLink struct {
	ParentID  string `json:"parentId"`
	Relation  string `json:"relation"`
	UpdatedAt int64  `json:"updatedAt"`
}

type handoffSegment struct {
	SessionID     string        `json:"sessionId"`
	NativeKey     string        `json:"nativeKey,omitempty"`
	Kind          protocol.Kind `json:"kind"`
	Model         string        `json:"model,omitempty"`
	StartedAt     int64         `json:"startedAt"`
	FromMessageID string        `json:"fromMessageId,omitempty"`
	ToMessageID   string        `json:"toMessageId,omitempty"`
	// Mode is "full" (fresh provider launch) or "delta" (resumed earlier
	// provider session in the same thread with intervening turns only).
	Mode string `json:"mode,omitempty"`
}

type handoffThread struct {
	ThreadID        string           `json:"threadId"`
	ActiveSessionID string           `json:"activeSessionId"`
	Segments        []handoffSegment `json:"segments"`
	UpdatedAt       int64            `json:"updatedAt"`
}

// follow keeps the thread's segments pointing at session: it fills in the
// conversation's key once the agent has one, and moves the segments of that
// conversation to the session's current ID, which changes when it is resumed
// in another window. It reports whether anything changed.
func (t *handoffThread) follow(session protocol.Session, key string) bool {
	if key == "" || session.State == protocol.StateEnded {
		return false
	}
	changed := false
	for i := range t.Segments {
		seg := &t.Segments[i]
		switch {
		case seg.SessionID == session.ID:
			if key != session.ID && (seg.NativeKey == "" || isPaneKey(seg.SessionID, seg.NativeKey)) {
				seg.NativeKey = key
				changed = true
			}
		case seg.NativeKey == key:
			seg.SessionID = session.ID
			changed = true
		}
	}
	if changed {
		t.ActiveSessionID = t.Segments[len(t.Segments)-1].SessionID
	}
	return changed
}

// has reports whether the segment is the session called id, or the
// conversation called key.
func (s handoffSegment) has(id, key string) bool {
	return s.SessionID == id || (key != "" && s.NativeKey == key)
}

func (t *handoffThread) clone() *handoffThread {
	if t == nil {
		return nil
	}
	cp := *t
	cp.Segments = append([]handoffSegment(nil), t.Segments...)
	return &cp
}

type linksPayload struct {
	Links    map[string]sessionLink    `json:"links,omitempty"`
	Handoffs map[string]*handoffThread `json:"handoffs,omitempty"`
}

type sessionLinks struct {
	mu              sync.Mutex
	path            string
	links           map[string]sessionLink
	handoffs        map[string]*handoffThread
	sessionToThread map[string]string
}

func sessionNativeKey(kind protocol.Kind, nativeID string) string {
	if kind == "" || nativeID == "" {
		return ""
	}
	return string(kind) + ":" + nativeID
}

// conversationKey is the key session's conversation keeps in any window, or
// "" while it has none: until the agent's first turn its NativeID is only the
// name of its tmux session, which is gone once that window closes.
func conversationKey(session protocol.Session) string {
	key := sessionNativeKey(session.Kind, session.NativeID)
	if isPaneKey(session.ID, key) {
		return ""
	}
	return key
}

// isPaneKey reports whether key only repeats the tmux session in sessionID.
func isPaneKey(sessionID, key string) bool {
	kind, name, ok := strings.Cut(key, ":")
	return ok && sessionID == kind+":tmux-"+name
}

func loadSessionLinks(path string) *sessionLinks {
	l := &sessionLinks{
		path:            path,
		links:           map[string]sessionLink{},
		handoffs:        map[string]*handoffThread{},
		sessionToThread: map[string]string{},
	}
	if path == "" {
		return l
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return l
	}
	var payload linksPayload
	if err := json.Unmarshal(raw, &payload); err == nil && (payload.Links != nil || payload.Handoffs != nil) {
		if payload.Links != nil {
			l.links = payload.Links
		}
		if payload.Handoffs != nil {
			l.handoffs = payload.Handoffs
		}
		l.rebuildIndexLocked()
		return l
	}
	// Legacy flat map[string]sessionLink format.
	var legacy map[string]sessionLink
	if err := json.Unmarshal(raw, &legacy); err == nil && legacy != nil {
		l.links = legacy
	}
	return l
}

func (l *sessionLinks) rebuildIndexLocked() {
	l.sessionToThread = map[string]string{}
	for tid, t := range l.handoffs {
		if t == nil {
			continue
		}
		if t.ActiveSessionID != "" {
			l.sessionToThread[t.ActiveSessionID] = tid
		}
		for _, seg := range t.Segments {
			if seg.SessionID != "" {
				l.sessionToThread[seg.SessionID] = tid
			}
			if seg.NativeKey != "" {
				l.sessionToThread[seg.NativeKey] = tid
			}
		}
	}
}

func (l *sessionLinks) threadForLocked(sessionID, nativeKey string) *handoffThread {
	if tid, ok := l.sessionToThread[sessionID]; ok {
		if t := l.handoffs[tid]; t != nil {
			return t
		}
	}
	if nativeKey != "" {
		if tid, ok := l.sessionToThread[nativeKey]; ok {
			if t := l.handoffs[tid]; t != nil {
				return t
			}
		}
	}
	return nil
}

// apply stamps ParentSessionID, Relation, and SupersededBy onto session when
// known, and mirrors entries under Kind:NativeID once a pane-keyed session
// resolves its native transcript ID so ended/resumed copies stay linked.
func (l *sessionLinks) apply(session protocol.Session) protocol.Session {
	if l == nil {
		return session
	}
	nativeKey := conversationKey(session)
	l.mu.Lock()
	link, ok := l.links[session.ID]
	changed := false
	if ok && nativeKey != "" && nativeKey != session.ID {
		if _, has := l.links[nativeKey]; !has {
			l.links[nativeKey] = link
			changed = true
		}
	} else if !ok && nativeKey != "" && nativeKey != session.ID {
		if nativeLink, has := l.links[nativeKey]; has {
			link = nativeLink
			ok = true
		}
	}

	if ok {
		session.ParentSessionID = link.ParentID
		session.Relation = link.Relation
		// A side chat stays with its thread when another agent takes the
		// thread over: the session it was opened from is hidden by then.
		if link.Relation == protocol.RelationSide {
			if thread := l.threadForLocked(link.ParentID, ""); thread != nil && thread.ActiveSessionID != "" {
				session.ParentSessionID = thread.ActiveSessionID
			}
		}
	}

	if thread := l.threadForLocked(session.ID, nativeKey); thread != nil && len(thread.Segments) > 1 {
		if thread.follow(session, nativeKey) {
			l.rebuildIndexLocked()
			changed = true
		}
		last := len(thread.Segments) - 1
		if thread.Segments[last].has(session.ID, nativeKey) {
			session.SupersededBy = ""
			session.ParentSessionID = thread.Segments[last-1].SessionID
			session.Relation = protocol.RelationHandoff
		} else if slices.ContainsFunc(thread.Segments[:last], func(seg handoffSegment) bool {
			return seg.has(session.ID, nativeKey)
		}) {
			session.SupersededBy = thread.ActiveSessionID
		}
	}

	if changed {
		_ = l.saveLocked()
	}
	l.mu.Unlock()
	return session
}

// before lists the sessions this one was started from: the thread a side chat
// or fork was opened on, and the agents that had a switched thread earlier.
func (l *sessionLinks) before(sessionID, nativeKey string) []string {
	if l == nil {
		return nil
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	var ids []string
	link, ok := l.links[sessionID]
	if !ok && nativeKey != "" {
		link, ok = l.links[nativeKey]
	}
	if ok {
		ids = append(ids, link.ParentID)
	}
	if thread := l.threadForLocked(sessionID, nativeKey); thread != nil {
		for _, seg := range thread.Segments {
			if seg.has(sessionID, nativeKey) {
				break
			}
			ids = append(ids, seg.SessionID)
		}
	}
	return ids
}

// handoffThreadFor returns a copy of the in-place handoff chain containing
// sessionID, or nil if the session has not been handed off across providers.
func (l *sessionLinks) handoffThreadFor(sessionID string) *handoffThread {
	if l == nil || sessionID == "" {
		return nil
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.threadForLocked(sessionID, "").clone()
}

// recordHandoff appends a cross-provider segment to the thread containing
// `from`, seals the outgoing segment's ToMessageID, and makes `toSessionID`
// the single active session for that thread.
func (l *sessionLinks) recordHandoff(
	from protocol.Session,
	fromLastMsgID string,
	toSessionID string,
	toKind protocol.Kind,
	toModel string,
	mode string,
	toFromMsgID string,
) (*handoffThread, error) {
	if l == nil || from.ID == "" || toSessionID == "" {
		return nil, nil
	}
	now := time.Now().UnixMilli()
	fromNative := conversationKey(from)

	l.mu.Lock()
	defer l.mu.Unlock()

	thread := l.threadForLocked(from.ID, fromNative)
	if thread == nil {
		started := from.StartedAt
		if started == 0 {
			started = now
		}
		thread = &handoffThread{
			ThreadID:        from.ID,
			ActiveSessionID: from.ID,
			Segments: []handoffSegment{{
				SessionID: from.ID,
				NativeKey: fromNative,
				Kind:      from.Kind,
				Model:     from.Model,
				StartedAt: started,
			}},
		}
		l.handoffs[thread.ThreadID] = thread
		l.sessionToThread[from.ID] = thread.ThreadID
		if fromNative != "" {
			l.sessionToThread[fromNative] = thread.ThreadID
		}
	}

	if len(thread.Segments) > 0 {
		last := &thread.Segments[len(thread.Segments)-1]
		if fromLastMsgID != "" {
			last.ToMessageID = fromLastMsgID
		}
		if last.Model == "" && from.Model != "" {
			last.Model = from.Model
		}
		if last.NativeKey == "" && fromNative != "" {
			last.NativeKey = fromNative
		}
	}

	if mode == "" {
		mode = "full"
	}
	thread.Segments = append(thread.Segments, handoffSegment{
		SessionID:     toSessionID,
		Kind:          toKind,
		Model:         toModel,
		StartedAt:     now,
		FromMessageID: toFromMsgID,
		Mode:          mode,
	})
	thread.ActiveSessionID = toSessionID
	thread.UpdatedAt = now
	l.sessionToThread[toSessionID] = thread.ThreadID

	// Also maintain the direct sessionLink record for compatibility.
	l.links[toSessionID] = sessionLink{
		ParentID:  from.ID,
		Relation:  protocol.RelationHandoff,
		UpdatedAt: now,
	}

	if len(l.handoffs) > maxHandoffThreads {
		ids := make([]string, 0, len(l.handoffs))
		for k := range l.handoffs {
			ids = append(ids, k)
		}
		sort.Slice(ids, func(i, j int) bool { return l.handoffs[ids[i]].UpdatedAt < l.handoffs[ids[j]].UpdatedAt })
		for _, old := range ids[:len(ids)-maxHandoffThreads] {
			delete(l.handoffs, old)
		}
		l.rebuildIndexLocked()
	}

	err := l.saveLocked()
	return thread.clone(), err
}

func (l *sessionLinks) set(id, parentID, relation string) error {
	if l == nil || id == "" || parentID == "" || relation == "" {
		return nil
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	l.links[id] = sessionLink{
		ParentID:  parentID,
		Relation:  relation,
		UpdatedAt: time.Now().UnixMilli(),
	}
	if len(l.links) > maxSessionLinks {
		ids := make([]string, 0, len(l.links))
		for k := range l.links {
			ids = append(ids, k)
		}
		sort.Slice(ids, func(i, j int) bool { return l.links[ids[i]].UpdatedAt < l.links[ids[j]].UpdatedAt })
		for _, old := range ids[:len(ids)-maxSessionLinks] {
			delete(l.links, old)
		}
	}
	return l.saveLocked()
}

func (l *sessionLinks) saveLocked() error {
	if l.path == "" {
		return nil
	}
	payload := linksPayload{
		Links:    l.links,
		Handoffs: l.handoffs,
	}
	raw, err := json.MarshalIndent(payload, "", "  ")
	if err != nil {
		return err
	}
	tmp := l.path + ".tmp"
	if err := os.WriteFile(tmp, raw, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, l.path)
}

// SetLinksFile keeps session parent/relation links in path.
func (d *Daemon) SetLinksFile(path string) {
	links := loadSessionLinks(path)
	d.mu.Lock()
	defer d.mu.Unlock()
	d.links = links
}
