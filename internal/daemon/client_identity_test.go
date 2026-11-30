package daemon

import (
	"context"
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
	var accepted []string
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
		accepted = append(accepted, token)
		mu.Unlock()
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
	mu.Lock()
	defer mu.Unlock()
	if last := accepted[len(accepted)-1]; last != "new-identity" {
		t.Fatalf("connected as %q after the reset (accepted %v)", last, accepted)
	}
}
