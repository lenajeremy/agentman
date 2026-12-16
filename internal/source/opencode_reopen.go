package source

import (
	"context"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Reopen brings back a session of OpenCode's whose server isn't running, as
// after the computer restarts. Nothing starts for the session itself: its
// server takes messages for any session it keeps, so OpenCode 2's service is
// started when no server is there, and the session is listed again.
func (s *OpenCodeSource) Reopen(ctx context.Context, sessionID string) error {
	native := strings.TrimPrefix(sessionID, string(protocol.KindOpenCode)+":")
	if len(s.findServers(ctx)) == 0 {
		_, ok, err := s.startedService(ctx)
		if err != nil {
			return err
		}
		if !ok {
			return errors.New("source: OpenCode isn't running. Start it with `am opencode` to carry this session on")
		}
	}
	listed, err := s.listEverySession(ctx)
	for _, item := range listed.sessions {
		if item.session.ID != native || item.base == "" {
			continue
		}
		s.rememberPastRoute(sessionID, openCodeSession{
			nativeID: native, baseURL: item.base, directory: item.session.directory(),
		})
		s.pastMu.Lock()
		if s.reopened == nil {
			s.reopened = map[string]time.Time{}
		}
		s.reopened[native] = time.Now()
		s.pastMu.Unlock()
		return nil
	}
	if err != nil {
		return err
	}
	return fmt.Errorf("source: OpenCode no longer has this session")
}

// listedSince reports whether a session is recent enough to list: it did
// something, or was reopened, within the idle window.
func (s *OpenCodeSource) listedSince(session ocSession, cutoff int64) bool {
	if openCodeUpdated(session) >= cutoff {
		return true
	}
	s.pastMu.RLock()
	defer s.pastMu.RUnlock()
	at, ok := s.reopened[session.ID]
	return ok && at.UnixMilli() >= cutoff
}
