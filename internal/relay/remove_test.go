package relay

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/lenajeremy/agentman/internal/protocol"
)

// pairAs redeems a fresh code for daemonToken, as a phone naming itself
// deviceID.
func pairAs(t *testing.T, base, daemonToken, deviceID string) string {
	t.Helper()
	code := requestPairCode(t, base, daemonToken)
	body, _ := json.Marshal(map[string]string{"code": code, "deviceId": deviceID})
	resp, err := http.Post(base+"/pair", "application/json", strings.NewReader(string(body)))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var out struct {
		Token string `json:"token"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil || out.Token == "" {
		t.Fatalf("pairing failed: HTTP %d", resp.StatusCode)
	}
	return out.Token
}

func dialApp(ctx context.Context, base, token string) (*websocket.Conn, *http.Response, error) {
	return websocket.Dial(ctx, wsAddr(base)+"/ws/app", &websocket.DialOptions{
		HTTPHeader: http.Header{"Authorization": []string{"Bearer " + token}},
	})
}

// readControls reads an app's frames until want arrives or the socket ends.
func readControl(ctx context.Context, app *websocket.Conn, want protocol.ControlType) (protocol.Control, error) {
	for {
		_, data, err := app.Read(ctx)
		if err != nil {
			return protocol.Control{}, err
		}
		var env protocol.Envelope
		if json.Unmarshal(data, &env) != nil {
			continue
		}
		var control protocol.Control
		if json.Unmarshal(env.Payload, &control) == nil && control.Type == want {
			return control, nil
		}
	}
}

func sendRemoved(t *testing.T, daemon *websocket.Conn, tokens ...string) {
	t.Helper()
	env, err := protocol.NewEnvelope("removed-1", protocol.PeerRelay, protocol.Control{Type: protocol.CtlRemovedDevices, Tokens: tokens})
	if err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(env)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if err := daemon.Write(ctx, websocket.MessageText, data); err != nil {
		t.Fatal(err)
	}
}

func tokenIDOf(t *testing.T, token string) string {
	t.Helper()
	_, _, id, err := VerifyDeviceTokenID(testSecret, token)
	if err != nil || id == "" {
		t.Fatalf("token id: %q %v", id, err)
	}
	return id
}

// A device its computer removed is told so and dropped at once, can't come
// back with the same token, and the account's other devices carry on.
func TestARemovedDeviceIsDroppedAndRefused(t *testing.T) {
	server, ts := newTestServer(t)
	const daemonToken = "daemon-token-remove"
	daemon := dialDaemon(t, server, ts.URL, daemonToken)
	lost := pairAs(t, ts.URL, daemonToken, "install-aaaaaaaaaaaa")
	kept := pairAs(t, ts.URL, daemonToken, "install-bbbbbbbbbbbb")

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	lostApp, _, err := dialApp(ctx, ts.URL, lost)
	if err != nil {
		t.Fatal(err)
	}
	defer lostApp.CloseNow()
	keptApp, _, err := dialApp(ctx, ts.URL, kept)
	if err != nil {
		t.Fatal(err)
	}
	defer keptApp.CloseNow()
	for _, app := range []*websocket.Conn{lostApp, keptApp} {
		if _, err := readControl(ctx, app, protocol.CtlHello); err != nil {
			t.Fatal(err)
		}
	}

	sendRemoved(t, daemon, tokenIDOf(t, lost))
	told, err := readControl(ctx, lostApp, protocol.CtlDeviceRemoved)
	if err != nil || !strings.Contains(told.Message, "removed") {
		t.Fatalf("the removed device was not told: %+v %v", told, err)
	}
	if _, _, err := lostApp.Read(ctx); err == nil {
		t.Fatal("the removed device's socket stayed open")
	}

	// Back with the same token: told it was removed and closed, never
	// registered.
	back, _, err := dialApp(ctx, ts.URL, lost)
	if err != nil {
		t.Fatal(err)
	}
	defer back.CloseNow()
	if _, err := readControl(ctx, back, protocol.CtlDeviceRemoved); err != nil {
		t.Fatalf("coming back, the removed device wasn't told: %v", err)
	}
	if _, _, err := back.Read(ctx); err == nil {
		t.Fatal("the removed device's new socket stayed open")
	}
	if n := len(server.hub.apps[DeriveAccount(daemonToken)]); n != 1 {
		t.Fatalf("%d devices registered, want only the kept one", n)
	}

	// The other device still reaches the daemon and hears from it.
	env, _ := protocol.NewEnvelope("ping-1", protocol.PeerApp, map[string]string{"type": "sessions"})
	data, _ := json.Marshal(env)
	if err := daemon.Write(ctx, websocket.MessageText, data); err != nil {
		t.Fatal(err)
	}
	if _, got, err := keptApp.Read(ctx); err != nil || !strings.Contains(string(got), "sessions") {
		t.Fatalf("the kept device lost the daemon's frames: %s %v", got, err)
	}

	// The same phone paired again gets a new token, which works.
	again := pairAs(t, ts.URL, daemonToken, "install-aaaaaaaaaaaa")
	if tokenIDOf(t, again) == tokenIDOf(t, lost) {
		t.Fatal("pairing again gave the removed token's id")
	}
	if app, _, err := dialApp(ctx, ts.URL, again); err != nil {
		t.Fatalf("the phone paired again was refused: %v", err)
	} else {
		app.CloseNow()
	}

	// An empty list takes every removal back.
	sendRemoved(t, daemon)
	deadline := time.Now().Add(5 * time.Second)
	for server.hub.Removed(DeriveAccount(daemonToken), tokenIDOf(t, lost)) {
		if time.Now().After(deadline) {
			t.Fatal("an empty list kept the removal")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// Only the daemon says which devices are removed: a device can't remove the
// others, or itself out of the way of another.
func TestADeviceCannotRemoveDevices(t *testing.T) {
	server, ts := newTestServer(t)
	const daemonToken = "daemon-token-device-remove"
	dialDaemon(t, server, ts.URL, daemonToken)
	first := pairAs(t, ts.URL, daemonToken, "install-cccccccccccc")
	second := pairAs(t, ts.URL, daemonToken, "install-dddddddddddd")

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	app, _, err := dialApp(ctx, ts.URL, first)
	if err != nil {
		t.Fatal(err)
	}
	defer app.CloseNow()
	sendRemoved(t, app, tokenIDOf(t, second))
	time.Sleep(100 * time.Millisecond)
	if server.hub.Removed(DeriveAccount(daemonToken), tokenIDOf(t, second)) {
		t.Fatal("a device removed another")
	}
}

// Two phones that paired with the same device id, as a second phone could
// to pass for the first, share a pairing but not a token: removing one
// leaves the other, and each is its own to remove.
func TestTokensAreTheirOwnUnderOnePairing(t *testing.T) {
	server, ts := newTestServer(t)
	const daemonToken = "daemon-token-same-id"
	server.hub.AddDaemon(DeriveAccount(daemonToken), nopConn{})
	one := pairAs(t, ts.URL, daemonToken, "install-eeeeeeeeeeee")
	two := pairAs(t, ts.URL, daemonToken, "install-eeeeeeeeeeee")
	_, pairingOne, idOne, _ := VerifyDeviceTokenID(testSecret, one)
	_, pairingTwo, idTwo, _ := VerifyDeviceTokenID(testSecret, two)
	if pairingOne != pairingTwo {
		t.Fatalf("one install, two pairings: %q %q", pairingOne, pairingTwo)
	}
	if idOne == idTwo {
		t.Fatal("two pairings shared a token id")
	}
}

func TestTokenOfConnection(t *testing.T) {
	for name, want := range map[string]string{
		"acc-p0123456789abcdef-t0123456789abcdef-1700000000": "t0123456789abcdef",
		"acc-p0123456789abcdef-1700000000":                   "",
		"acc-1700000000":                                     "",
		"":                                                   "",
	} {
		if got := TokenOfConnection(name); got != want {
			t.Errorf("%q: %q, want %q", name, got, want)
		}
	}
}

// A code is redeemed only while the computer that made it is connected: it
// must hear which token the code went to. While it is away the code is
// kept, and works once it is back.
func TestACodeWaitsForItsComputer(t *testing.T) {
	server, ts := newTestServer(t)
	const daemonToken = "daemon-token-away"
	daemon := dialDaemon(t, server, ts.URL, daemonToken)
	code := requestPairCode(t, ts.URL, daemonToken)
	daemon.CloseNow()
	account := DeriveAccount(daemonToken)
	for online, _ := server.hub.DaemonOnline(account); online; online, _ = server.hub.DaemonOnline(account) {
		time.Sleep(5 * time.Millisecond)
	}
	redeem := func() int {
		body, _ := json.Marshal(map[string]string{"code": code, "deviceId": "install-waiting00001"})
		resp, err := http.Post(ts.URL+"/pair", "application/json", strings.NewReader(string(body)))
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		return resp.StatusCode
	}
	if got := redeem(); got != http.StatusServiceUnavailable {
		t.Fatalf("with the computer away: HTTP %d", got)
	}
	dialDaemon(t, server, ts.URL, daemonToken)
	if got := redeem(); got != http.StatusOK {
		t.Fatalf("with the computer back, the kept code: HTTP %d", got)
	}
}
