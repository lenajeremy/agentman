package daemon

import (
	"encoding/json"
	"os"
	"sort"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Session lineage: which parent session a side chat, fork, or cross-provider
// handoff came from. Kept in links.json so restarts and ended sessions retain
// their relationship. Pane-keyed sessions (such as codex:tmux-%1) are also
// aliased under Kind:NativeID once discovery resolves their native ID.

const maxSessionLinks = 500

type sessionLink struct {
	ParentID  string `json:"parentId"`
	Relation  string `json:"relation"`
	UpdatedAt int64  `json:"updatedAt"`
}

type sessionLinks struct {
	mu    sync.Mutex
	path  string
	links map[string]sessionLink
}

func loadSessionLinks(path string) *sessionLinks {
	l := &sessionLinks{path: path, links: map[string]sessionLink{}}
	if path == "" {
		return l
	}
	if raw, err := os.ReadFile(path); err == nil {
		_ = json.Unmarshal(raw, &l.links)
	}
	return l
}

// apply stamps ParentSessionID and Relation onto session when known, and
// mirrors the entry under Kind:NativeID once a pane-keyed session resolves its
// native transcript ID so ended/resumed copies stay linked.
func (l *sessionLinks) apply(session protocol.Session) protocol.Session {
	if l == nil {
		return session
	}
	nativeKey := ""
	if session.Kind != "" && session.NativeID != "" {
		nativeKey = string(session.Kind) + ":" + session.NativeID
	}
	l.mu.Lock()
	link, ok := l.links[session.ID]
	needAlias := false
	if ok && nativeKey != "" && nativeKey != session.ID {
		if _, has := l.links[nativeKey]; !has {
			l.links[nativeKey] = link
			needAlias = true
		}
	} else if !ok && nativeKey != "" && nativeKey != session.ID {
		if nativeLink, has := l.links[nativeKey]; has {
			link = nativeLink
			ok = true
		}
	}
	var persistErr error
	if needAlias {
		persistErr = l.saveLocked()
	}
	l.mu.Unlock()
	_ = persistErr
	if !ok {
		return session
	}
	session.ParentSessionID = link.ParentID
	session.Relation = link.Relation
	return session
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
	raw, err := json.MarshalIndent(l.links, "", "  ")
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
