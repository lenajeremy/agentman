package daemon

import (
	"context"
	"maps"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/lenajeremy/agentman/internal/protocol"
)

// Reset all pairings can give the Mac a new identity while it is dialing
// the relay. The dial that finishes as the old identity must not become the
// connection: that would let the old devices back.
func TestAResetWhileDialingDoesntConnectAsTheOldIdentity(t *testing.T) {
	gate := make(chan struct{})
	var mu sync.Mutex
	open := map[string]int{} // connections the relay holds, by identity
	relay := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		token := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
		if token == "old-identity" {
			<-gate
		}
		conn, err := websocket.Accept(w, r, nil)
		if err != nil {
			return
		}
		mu.Lock()
		open[token]++
		mu.Unlock()
		defer func() {
			mu.Lock()
			defer mu.Unlock()
			if open[token]--; open[token] == 0 {
				delete(open, token)
			}
		}()
		for {
			if _, _, err := conn.Read(context.Background()); err != nil {
				return
			}
		}
	}))
	defer relay.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	client := NewClient(relay.URL, "old-identity")
	connected := make(chan struct{}, 4)
	client.OnStatus = func(up bool, _ string) {
		if up {
			connected <- struct{}{}
		}
	}
	go func() {
		_ = client.Run(ctx, func(context.Context, string, protocol.Request) protocol.Event { return protocol.Event{} })
	}()
	time.Sleep(200 * time.Millisecond) // the old identity's dial is waiting
	client.SetToken("new-identity")
	close(gate)

	select {
	case <-connected:
	case <-ctx.Done():
		t.Fatal("never connected")
	}
	// The Mac hears it is connected before the relay has written it down, and
	// the old dial, let go, is closed in its own time. A Mac connected as its
	// old identity would stay so.
	var held map[string]int
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		mu.Lock()
		held = maps.Clone(open)
		mu.Unlock()
		if len(held) == 1 && held["new-identity"] == 1 {
			return
		}
	}
	t.Fatalf("connected as %v after the reset", held)
}
