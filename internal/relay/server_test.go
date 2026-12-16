package relay

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/coder/websocket/wsjson"
	"github.com/lenajeremy/agentman/internal/protocol"
)

const testSecret = "test-secret-long-enough"

func newTestServer(t *testing.T) (*Server, *httptest.Server) {
	t.Helper()
	// Tests forge X-Forwarded-For to stand in for distinct callers, which only
	// means anything when the header is trusted.
	server := NewServer(testSecret, "test", slog.New(slog.DiscardHandler), true)
	http := httptest.NewServer(server.Handler())
	t.Cleanup(http.Close)
	return server, http
}

func wsAddr(httpURL string) string {
	return "ws" + strings.TrimPrefix(httpURL, "http")
}

// dialDaemon connects as a daemon using a raw token.
func dialDaemon(t *testing.T, server *Server, base, token string) *websocket.Conn {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	ws, _, err := websocket.Dial(ctx, wsAddr(base)+"/ws/daemon", &websocket.DialOptions{
		HTTPHeader: http.Header{"Authorization": []string{"Bearer " + token}},
	})
	if err != nil {
		t.Fatalf("daemon dial: %v", err)
	}
	t.Cleanup(func() { ws.CloseNow() })
	// The handshake finishes before the relay registers the daemon, and an
	// app that connects in between is told it is offline. Wait, as
	// startTunnel waits for its link, so no test depends on that race.
	deadline := time.Now().Add(5 * time.Second)
	for {
		if online, _ := server.hub.DaemonOnline(DeriveAccount(token)); online {
			return ws
		}
		if time.Now().After(deadline) {
			t.Fatal("the relay never registered the daemon")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// A daemon's handshake completes before the relay registers it, so a test
// that dials a daemon and then connects an app could be told the daemon was
// offline. That window is what made TestAppSeesDaemonOnlineOnConnect fail a
// release now and then: dialDaemon must return only once the daemon counts as
// connected. Widened here so it fails every time rather than once in thousands.
func TestDialDaemonReturnsOnceTheRelayHasRegisteredIt(t *testing.T) {
	server, ts := newTestServer(t)
	server.beforeDaemonRegistered = func() { time.Sleep(100 * time.Millisecond) }
	const token = "daemon-token-registered"
	dialDaemon(t, server, ts.URL, token)
	if online, _ := server.hub.DaemonOnline(DeriveAccount(token)); !online {
		t.Fatal("dialDaemon returned before the relay registered the daemon")
	}
}

// requestPairCode asks the relay for a code over HTTP.
func requestPairCode(t *testing.T, base, daemonToken string) string {
	t.Helper()
	req, err := http.NewRequest(http.MethodPost, base+"/pair/code", nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Authorization", "Bearer "+daemonToken)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(resp.Body)
		t.Fatalf("pair/code: HTTP %d: %s", resp.StatusCode, body)
	}
	var out struct {
		Code string `json:"code"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&out); err != nil {
		t.Fatal(err)
	}
	return out.Code
}

// redeem exchanges a code for a device token.
func redeem(t *testing.T, base, code string) (string, int) {
	t.Helper()
	body, _ := json.Marshal(map[string]string{"code": code, "deviceId": "test"})
	resp, err := http.Post(base+"/pair", "application/json", strings.NewReader(string(body)))
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var out struct {
		Token string `json:"token"`
	}
	_ = json.NewDecoder(resp.Body).Decode(&out)
	return out.Token, resp.StatusCode
}

func TestPairingDoesNotDisconnectTheDaemon(t *testing.T) {
	// Regression: pairing used to be a websocket control frame, so requesting
	// a code opened a second daemon socket, which replaced the live one and
	// knocked the real daemon offline every time the user paired a device.
	server, ts := newTestServer(t)
	const daemonToken = "daemon-token"

	daemon := dialDaemon(t, server, ts.URL, daemonToken)

	for range 3 {
		if code := requestPairCode(t, ts.URL, daemonToken); code == "" {
			t.Fatal("empty pairing code")
		}
	}

	// The daemon socket must still be usable: a read with a short deadline
	// should time out (nothing to read), not report a closed connection.
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer cancel()
	_, _, err := daemon.Read(ctx)
	if err != nil && ctx.Err() == nil {
		t.Fatalf("pairing disconnected the daemon: %v", err)
	}
}

func TestWebsocketPairRequestsAreRateLimited(t *testing.T) {
	server, ts := newTestServer(t)
	server.perClientPairings = newLimiter(1, time.Minute)
	server.globalPairings = newLimiter(10, time.Minute)
	daemon := dialDaemon(t, server, ts.URL, "daemon-token")

	for index := range 2 {
		envelope, err := protocol.NewEnvelope(fmt.Sprintf("pair-%d", index), protocol.PeerRelay,
			protocol.Control{Type: protocol.CtlPairRequest})
		if err != nil {
			t.Fatal(err)
		}
		if err := wsjson.Write(context.Background(), daemon, envelope); err != nil {
			t.Fatal(err)
		}
		var reply protocol.Envelope
		if err := wsjson.Read(context.Background(), daemon, &reply); err != nil {
			t.Fatal(err)
		}
		var control protocol.Control
		if err := json.Unmarshal(reply.Payload, &control); err != nil {
			t.Fatal(err)
		}
		want := protocol.CtlPairCode
		if index == 1 {
			want = protocol.CtlError
		}
		if control.Type != want {
			t.Fatalf("reply %d = %q, want %q", index, control.Type, want)
		}
	}
}

func TestAppSeesDaemonOnlineOnConnect(t *testing.T) {
	server, ts := newTestServer(t)
	const daemonToken = "daemon-token"
	dialDaemon(t, server, ts.URL, daemonToken)

	code := requestPairCode(t, ts.URL, daemonToken)
	deviceToken, status := redeem(t, ts.URL, code)
	if status != http.StatusOK || deviceToken == "" {
		t.Fatalf("redeem failed: HTTP %d", status)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	app, _, err := websocket.Dial(ctx, wsAddr(ts.URL)+"/ws/app", &websocket.DialOptions{
		HTTPHeader: http.Header{"Authorization": []string{"Bearer " + deviceToken}},
	})
	if err != nil {
		t.Fatalf("app dial: %v", err)
	}
	defer app.CloseNow()

	_, data, err := app.Read(ctx)
	if err != nil {
		t.Fatal(err)
	}
	var env protocol.Envelope
	if err := json.Unmarshal(data, &env); err != nil {
		t.Fatal(err)
	}
	var control protocol.Control
	if err := json.Unmarshal(env.Payload, &control); err != nil {
		t.Fatal(err)
	}
	if control.Type != protocol.CtlHello {
		t.Fatalf("first frame = %q, want hello", control.Type)
	}
	if !control.DaemonOnline {
		t.Error("hello reported the daemon offline while it was connected")
	}
}

func TestAppFrameReachesDaemon(t *testing.T) {
	server, ts := newTestServer(t)
	const daemonToken = "daemon-token"
	daemon := dialDaemon(t, server, ts.URL, daemonToken)

	code := requestPairCode(t, ts.URL, daemonToken)
	deviceToken, _ := redeem(t, ts.URL, code)

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	app, _, err := websocket.Dial(ctx, wsAddr(ts.URL)+"/ws/app", &websocket.DialOptions{
		HTTPHeader: http.Header{"Authorization": []string{"Bearer " + deviceToken}},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer app.CloseNow()

	env, err := protocol.NewEnvelope("req-1", protocol.PeerDaemon,
		protocol.Request{Type: protocol.ReqListSessions})
	if err != nil {
		t.Fatal(err)
	}
	frame, _ := json.Marshal(env)
	if err := app.Write(ctx, websocket.MessageText, frame); err != nil {
		t.Fatal(err)
	}

	// The relay's own word to the daemon, that the code was redeemed, comes
	// first.
	var got protocol.Envelope
	for {
		_, data, err := daemon.Read(ctx)
		if err != nil {
			t.Fatalf("daemon did not receive the app's request: %v", err)
		}
		if err := json.Unmarshal(data, &got); err != nil {
			t.Fatal(err)
		}
		if got.To != protocol.PeerRelay {
			break
		}
	}
	if got.ID != "req-1" {
		t.Errorf("frame id = %q, want the app's original id", got.ID)
	}
	if got.From == "" {
		t.Error("relay did not identify the app connection for subscription ownership")
	}
}

func TestAppTokenIsRequired(t *testing.T) {
	_, ts := newTestServer(t)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	for _, token := range []string{"", "garbage", "a.b"} {
		_, _, err := websocket.Dial(ctx, wsAddr(ts.URL)+"/ws/app?token="+token, nil)
		if err == nil {
			t.Errorf("app connected with token %q", token)
		}
	}
}

// A browser cannot set an Authorization header on a websocket, so the web
// build offers its device token as a subprotocol instead of in the URL.
func TestAppTokenSubprotocolAuthenticates(t *testing.T) {
	server, ts := newTestServer(t)
	const daemonToken = "daemon-token"
	dialDaemon(t, server, ts.URL, daemonToken)
	deviceToken, _ := redeem(t, ts.URL, requestPairCode(t, ts.URL, daemonToken))

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	app, resp, err := websocket.Dial(ctx, wsAddr(ts.URL)+"/ws/app", &websocket.DialOptions{
		Subprotocols: []string{AppSubprotocol, AppTokenSubprotocolPrefix + deviceToken},
	})
	if err != nil {
		t.Fatalf("app dial with a token subprotocol: %v", err)
	}
	defer app.CloseNow()

	// The browser requires one of its offers back; it must never be the token.
	if got := app.Subprotocol(); got != AppSubprotocol {
		t.Errorf("selected subprotocol = %q, want %q", got, AppSubprotocol)
	}
	if echoed := resp.Header.Get("Sec-WebSocket-Protocol"); strings.Contains(echoed, deviceToken) {
		t.Errorf("handshake echoed the device token: %q", echoed)
	}

	_, data, err := app.Read(ctx)
	if err != nil {
		t.Fatalf("no hello over a subprotocol-authenticated socket: %v", err)
	}
	var env protocol.Envelope
	if err := json.Unmarshal(data, &env); err != nil {
		t.Fatal(err)
	}
}

func TestAppTokenSubprotocolMustBeValid(t *testing.T) {
	_, ts := newTestServer(t)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	for _, offered := range [][]string{
		{AppSubprotocol},
		{AppSubprotocol, AppTokenSubprotocolPrefix},
		{AppSubprotocol, AppTokenSubprotocolPrefix + "garbage"},
		{AppSubprotocol, AppTokenSubprotocolPrefix + "a.b"},
	} {
		if _, _, err := websocket.Dial(ctx, wsAddr(ts.URL)+"/ws/app",
			&websocket.DialOptions{Subprotocols: offered}); err == nil {
			t.Errorf("app connected offering %q", offered)
		}
	}
}

func TestSubprotocolToken(t *testing.T) {
	for _, tc := range []struct {
		headers []string
		want    string
	}{
		{nil, ""},
		{[]string{"agentman.v1"}, ""},
		{[]string{"agentman.v1, agentman.token.abc.def"}, "abc.def"},
		{[]string{"agentman.v1", "agentman.token.abc"}, "abc"},
		{[]string{"agentman.token."}, ""},
		{[]string{"other.token.abc"}, ""},
	} {
		r := httptest.NewRequest(http.MethodGet, "/ws/app", nil)
		for _, h := range tc.headers {
			r.Header.Add("Sec-WebSocket-Protocol", h)
		}
		if got := subprotocolToken(r); got != tc.want {
			t.Errorf("subprotocolToken(%q) = %q, want %q", tc.headers, got, tc.want)
		}
	}
}

func TestPairCodeRequiresDaemonToken(t *testing.T) {
	_, ts := newTestServer(t)
	resp, err := http.Post(ts.URL+"/pair/code", "application/json", nil)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Errorf("HTTP %d, want 401 for an unauthenticated code request", resp.StatusCode)
	}
}

func TestPairBodyTimeoutReleasesCapacity(t *testing.T) {
	server, ts := newTestServer(t)
	server.pairingRequests = make(chan struct{}, 1)
	server.pairingReadTimeout = 250 * time.Millisecond
	// A code is redeemed only while its computer is connected.
	server.hub.AddDaemon(DeriveAccount("daemon-token"), nopConn{})

	secrets, err := server.hub.NewPairing(DeriveAccount("daemon-token"))
	if err != nil {
		t.Fatal(err)
	}

	// Send an incomplete body over a real TCP connection. A ResponseRecorder
	// cannot exercise ResponseController's connection deadline.
	conn, err := net.Dial("tcp", strings.TrimPrefix(ts.URL, "http://"))
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if err := conn.SetDeadline(time.Now().Add(3 * time.Second)); err != nil {
		t.Fatal(err)
	}
	request := "POST /pair HTTP/1.1\r\n" +
		"Host: " + strings.TrimPrefix(ts.URL, "http://") + "\r\n" +
		"Content-Type: application/json\r\n" +
		"Content-Length: 1024\r\n" +
		"Connection: close\r\n\r\n{"
	if _, err := io.WriteString(conn, request); err != nil {
		t.Fatal(err)
	}

	deadline := time.Now().Add(time.Second)
	for len(server.pairingRequests) != 1 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if len(server.pairingRequests) != 1 {
		t.Fatal("slow request never occupied pairing capacity")
	}

	// Capacity is bounded while the slow body is outstanding. This request
	// must be rejected without consuming its valid single-use token.
	if _, status := redeem(t, ts.URL, secrets.Token); status != http.StatusServiceUnavailable {
		t.Fatalf("request during slow body returned HTTP %d, want %d", status, http.StatusServiceUnavailable)
	}

	rawRequest, err := http.NewRequest(http.MethodPost, ts.URL+"/pair", nil)
	if err != nil {
		t.Fatal(err)
	}
	response, err := http.ReadResponse(bufio.NewReader(conn), rawRequest)
	if err != nil {
		t.Fatalf("read slow request response: %v", err)
	}
	response.Body.Close()
	if response.StatusCode != http.StatusRequestTimeout {
		t.Fatalf("slow body returned HTTP %d, want %d", response.StatusCode, http.StatusRequestTimeout)
	}

	deadline = time.Now().Add(time.Second)
	for len(server.pairingRequests) != 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	if len(server.pairingRequests) != 0 {
		t.Fatal("timed-out request did not release pairing capacity")
	}

	if token, status := redeem(t, ts.URL, secrets.Token); status != http.StatusOK || token == "" {
		t.Fatalf("valid request after timeout returned HTTP %d with token %q", status, token)
	}
}

func TestPairBodySizeLimitIsPreserved(t *testing.T) {
	server, ts := newTestServer(t)
	server.hub.AddDaemon(DeriveAccount("daemon-token"), nopConn{})
	secrets, err := server.hub.NewPairing(DeriveAccount("daemon-token"))
	if err != nil {
		t.Fatal(err)
	}

	body, err := json.Marshal(map[string]string{
		"code":    secrets.Token,
		"padding": strings.Repeat("x", 4096),
	})
	if err != nil {
		t.Fatal(err)
	}
	resp, err := http.Post(ts.URL+"/pair", "application/json", strings.NewReader(string(body)))
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusBadRequest {
		t.Fatalf("oversized body returned HTTP %d, want %d", resp.StatusCode, http.StatusBadRequest)
	}

	// Rejecting the oversized document must happen before its embedded token
	// is redeemed.
	if token, status := redeem(t, ts.URL, secrets.Token); status != http.StatusOK || token == "" {
		t.Fatalf("oversized body consumed the pairing token; retry returned HTTP %d", status)
	}
}

func TestDaemonTokenIsRejectedInQueryString(t *testing.T) {
	_, ts := newTestServer(t)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	if ws, _, err := websocket.Dial(ctx,
		wsAddr(ts.URL)+"/ws/daemon?token=daemon-root-secret", nil); err == nil {
		ws.CloseNow()
		t.Fatal("daemon root token in a query string was accepted")
	}
}

func TestPairCodeCreationIsRateLimited(t *testing.T) {
	_, ts := newTestServer(t)
	var blocked bool
	for range 40 {
		req, err := http.NewRequest(http.MethodPost, ts.URL+"/pair/code", nil)
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Authorization", "Bearer attacker-chosen-account")
		req.Header.Set("X-Forwarded-For", "198.51.100.44")
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
		if resp.StatusCode == http.StatusTooManyRequests {
			blocked = true
			break
		}
	}
	if !blocked {
		t.Fatal("anonymous pairing creation was never rate limited")
	}
}

func TestPeerDirectionPolicy(t *testing.T) {
	allowed := []struct {
		from protocol.Peer
		to   protocol.Peer
	}{
		{protocol.PeerApp, protocol.PeerDaemon},
		{protocol.PeerApp, protocol.PeerRelay},
		{protocol.PeerDaemon, protocol.PeerApp},
		{protocol.PeerDaemon, protocol.PeerRelay},
	}
	for _, route := range allowed {
		if !allowedDestination(route.from, route.to) {
			t.Errorf("route %s -> %s was rejected", route.from, route.to)
		}
	}
	if allowedDestination(protocol.PeerApp, protocol.PeerApp) {
		t.Error("an app can impersonate the daemon to other apps")
	}
	if allowedDestination(protocol.PeerDaemon, protocol.PeerDaemon) {
		t.Error("a daemon can reflect frames back into itself")
	}
}

func TestBruteForceIsRateLimitedPerCaller(t *testing.T) {
	server, ts := newTestServer(t)
	const daemonToken = "daemon-token"
	dialDaemon(t, server, ts.URL, daemonToken)
	code := requestPairCode(t, ts.URL, daemonToken)

	guess := func(from, code string) int {
		body, _ := json.Marshal(map[string]string{"code": code, "deviceId": "x"})
		req, err := http.NewRequest(http.MethodPost, ts.URL+"/pair", strings.NewReader(string(body)))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-Forwarded-For", from)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		return resp.StatusCode
	}

	// An attacker walking the code space gets cut off well before a six-digit
	// space is anywhere near exhausted.
	var blocked bool
	for range 30 {
		if guess("10.0.0.9", "00000000") == http.StatusTooManyRequests {
			blocked = true
			break
		}
	}
	if !blocked {
		t.Fatal("guessing was never rate limited")
	}

	// And the victim, on a different address, can still pair — the whole point
	// of charging the caller rather than the code.
	if status := guess("10.0.0.1", code); status != http.StatusOK {
		t.Errorf("victim got HTTP %d; an attacker's guessing locked out a real user", status)
	}
}

func TestOneCallersGuessingDoesNotAffectAnother(t *testing.T) {
	// The property that replaced sharding. An earlier design charged failures
	// to a group of accounts, which meant one person mistyping could stop
	// everyone in that group from pairing. Behind a proxy that overwrites
	// X-Forwarded-For the caller is known exactly, so a failure is charged to
	// them alone and no innocent user is ever caught in it.
	server, ts := newTestServer(t)
	server.hub.AddDaemon(DeriveAccount("victim-daemon"), nopConn{})
	code, err := server.hub.NewPairingCode(DeriveAccount("victim-daemon"))
	if err != nil {
		t.Fatal(err)
	}

	guess := func(from, code string) int {
		body, _ := json.Marshal(map[string]string{"code": code, "deviceId": "x"})
		req, _ := http.NewRequest(http.MethodPost, ts.URL+"/pair", strings.NewReader(string(body)))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-Forwarded-For", from)
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		return resp.StatusCode
	}

	// One caller guesses until they are cut off.
	var blocked bool
	for range 30 {
		if guess("198.51.100.7", "00000000") == http.StatusTooManyRequests {
			blocked = true
			break
		}
	}
	if !blocked {
		t.Fatal("guessing was never rate limited")
	}

	// Everyone else is unaffected, including the owner of a real code.
	if status := guess("203.0.113.9", "11111111"); status != http.StatusForbidden {
		t.Errorf("an unrelated caller got HTTP %d, want 403 — they were caught "+
			"in someone else's rate limit", status)
	}
	if _, status := redeem(t, ts.URL, code); status != http.StatusOK {
		t.Errorf("the victim could not pair (HTTP %d) while another caller was "+
			"being rate limited", status)
	}
}

func TestIPv6CallersAreGroupedBySubnet(t *testing.T) {
	// A single subscriber is routinely handed a /64, so limiting per full v6
	// address would give one attacker 2^64 buckets and no limit at all.
	server, _ := newTestServer(t)
	req := func(addr string) string {
		r, _ := http.NewRequest(http.MethodPost, "http://x/pair", nil)
		r.Header.Set("X-Forwarded-For", addr)
		return server.clientKey(r)
	}
	if a, b := req("2001:db8:1:2::1"), req("2001:db8:1:2::9999"); a != b {
		t.Errorf("addresses in one /64 landed in different buckets: %q vs %q", a, b)
	}
	if a, b := req("2001:db8:1:2::1"), req("2001:db8:9:9::1"); a == b {
		t.Errorf("different /64s shared a bucket: %q", a)
	}
}

func TestForgedForwardedForIsIgnoredWithoutAProxy(t *testing.T) {
	// The header is client-supplied. A relay exposed directly must not believe
	// it, or an attacker mints a fresh bucket per request and per-caller
	// limiting stops existing.
	direct := NewServer(testSecret, "test", slog.New(slog.DiscardHandler), false)

	r, _ := http.NewRequest(http.MethodPost, "http://x/pair", nil)
	r.RemoteAddr = "192.0.2.10:5555"
	r.Header.Set("X-Forwarded-For", "198.51.100.1")

	if key := direct.clientKey(r); key != "192.0.2.10" {
		t.Errorf("clientKey = %q, want the socket address — a forged header was believed", key)
	}
}

func TestSuccessfulPairingSpendsNoBudget(t *testing.T) {
	// Only failures are charged. If a correct code consumed budget too, heavy
	// legitimate use would eventually rate limit itself.
	server, ts := newTestServer(t)
	account := DeriveAccount("busy-daemon")
	server.hub.AddDaemon(account, nopConn{})

	for range 40 {
		code, err := server.hub.NewPairingCode(account)
		if err != nil {
			t.Fatal(err)
		}
		if _, status := redeem(t, ts.URL, code); status != http.StatusOK {
			t.Fatalf("a valid pairing was rejected with HTTP %d after repeated "+
				"successful pairings", status)
		}
	}
}

func TestScannedTokenPairsAndIsNotRateLimited(t *testing.T) {
	// The reason the QR path exists: a scanned secret is never typed, so it can
	// carry 128 bits, and at that size guessing is not a threat the relay has
	// to defend against. That in turn means a flood of wrong typed codes — the
	// thing that can still exhaust a shard budget — cannot stop someone from
	// pairing by scanning.
	server, ts := newTestServer(t)
	account := DeriveAccount("daemon-token")
	server.hub.AddDaemon(account, nopConn{})

	secrets, err := server.hub.NewPairing(account)
	if err != nil {
		t.Fatal(err)
	}
	if !IsPairingToken(secrets.Token) {
		t.Fatalf("token %q is not recognised as one", secrets.Token)
	}

	// Exhaust this caller's typed-code budget.
	for range 30 {
		body, _ := json.Marshal(map[string]string{"code": "00000000"})
		resp, err := http.Post(ts.URL+"/pair", "application/json", strings.NewReader(string(body)))
		if err != nil {
			t.Fatal(err)
		}
		resp.Body.Close()
	}
	if _, status := redeem(t, ts.URL, secrets.Code); status != http.StatusTooManyRequests {
		t.Fatalf("typed path returned HTTP %d, want 429 — the setup did not exhaust it", status)
	}

	// The scanned token still works.
	token, status := redeem(t, ts.URL, secrets.Token)
	if status != http.StatusOK || token == "" {
		t.Fatalf("scanning returned HTTP %d; a long secret needs no rate limiting", status)
	}
}

func TestRedeemingOneSecretRetiresTheOther(t *testing.T) {
	// A pairing consumed by scanning must not still be redeemable by typing,
	// or the unused half would linger as a second way in for its full minute.
	server, ts := newTestServer(t)
	server.hub.AddDaemon(DeriveAccount("daemon-token"), nopConn{})
	secrets, err := server.hub.NewPairing(DeriveAccount("daemon-token"))
	if err != nil {
		t.Fatal(err)
	}

	if _, status := redeem(t, ts.URL, secrets.Token); status != http.StatusOK {
		t.Fatalf("scanning failed with HTTP %d", status)
	}
	if _, status := redeem(t, ts.URL, secrets.Code); status == http.StatusOK {
		t.Error("the typed code still worked after the pairing was scanned")
	}
}

func TestConnectionCapacityIsBoundedPerClient(t *testing.T) {
	server := NewServer(testSecret, "test", nil, false)
	client := "203.0.113.7"
	for range maxConnectionsPerClient {
		if !server.acquireConnection(httptest.NewRecorder(), client) {
			t.Fatal("client was rejected below its connection ceiling")
		}
	}

	rejected := httptest.NewRecorder()
	if server.acquireConnection(rejected, client) {
		t.Fatal("one client occupied more than its connection ceiling")
	}
	if rejected.Code != http.StatusTooManyRequests {
		t.Fatalf("rejection status = %d, want %d", rejected.Code, http.StatusTooManyRequests)
	}

	// Another caller still has capacity; this is an isolation limit, not a
	// smaller accidental global limit.
	other := "203.0.113.8"
	if !server.acquireConnection(httptest.NewRecorder(), other) {
		t.Fatal("one abusive client exhausted another client's capacity")
	}
	server.releaseConnection(other)

	for range maxConnectionsPerClient {
		server.releaseConnection(client)
	}
	if len(server.connections) != 0 || len(server.clientConnections) != 0 {
		t.Fatal("released connections leaked capacity bookkeeping")
	}
}

func TestHealthExposesNoUserData(t *testing.T) {
	server, ts := newTestServer(t)
	dialDaemon(t, server, ts.URL, "daemon-token")

	resp, err := http.Get(ts.URL + "/health")
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(resp.Body)

	var payload map[string]any
	if err := json.Unmarshal(body, &payload); err != nil {
		t.Fatal(err)
	}
	// Status only — there must be no endpoint that could leak a session, a
	// message, an account identifier, or how many people use the relay.
	allowed := map[string]bool{"status": true, "version": true, "storage": true}
	for key := range payload {
		if !allowed[key] {
			t.Errorf("/health exposes unexpected field %q", key)
		}
	}
	if strings.Contains(string(body), "daemon-token") {
		t.Error("/health leaked a daemon token")
	}
}

// Behind a proxy that appends, the caller's own X-Forwarded-For comes first
// and the address the proxy saw last. Believing the first gave every forged
// value a fresh bucket of pairing guesses.
func TestAppendingProxyKeysOnTheAddressItSaw(t *testing.T) {
	server, _ := newTestServer(t)
	key := func(headers ...string) string {
		r, _ := http.NewRequest(http.MethodPost, "http://x/pair", nil)
		r.RemoteAddr = "10.0.0.1:443"
		for _, h := range headers {
			r.Header.Add("X-Forwarded-For", h)
		}
		return server.clientKey(r)
	}
	if a, b := key("198.51.100.1, 203.0.113.7"), key("198.51.100.2, 203.0.113.7"); a != b || a != "203.0.113.7" {
		t.Errorf("forged left-hand addresses gave buckets %q and %q, want both 203.0.113.7", a, b)
	}
	// The same, with the proxy's address on a header line of its own.
	if got := key("198.51.100.9", "203.0.113.7"); got != "203.0.113.7" {
		t.Errorf("two header lines: %q, want 203.0.113.7", got)
	}
	// An overwriting proxy leaves one address: the caller's.
	if got := key("203.0.113.8"); got != "203.0.113.8" {
		t.Errorf("one address: %q", got)
	}
}

// A sealed frame is a third bigger than the frame it seals. The relay says,
// as a daemon connects, how big a frame it takes, and takes one that big.
func TestADaemonMaySendSealedFramesBiggerThanBefore(t *testing.T) {
	server, ts := newTestServer(t)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	const token = "daemon-token-big-frames"
	daemon, resp, err := websocket.Dial(ctx, wsAddr(ts.URL)+"/ws/daemon", &websocket.DialOptions{
		HTTPHeader: http.Header{"Authorization": []string{"Bearer " + token}},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer daemon.CloseNow()
	if got := resp.Header.Get(protocol.MaxFrameHeader); got != "6291456" {
		t.Fatalf("the relay said %q", got)
	}
	for online, _ := server.hub.DaemonOnline(DeriveAccount(token)); !online; online, _ = server.hub.DaemonOnline(DeriveAccount(token)) {
		time.Sleep(5 * time.Millisecond)
	}
	appToken := pairAs(t, ts.URL, token, "install-bigframes1")
	app, _, err := dialApp(ctx, ts.URL, appToken)
	if err != nil {
		t.Fatal(err)
	}
	defer app.CloseNow()
	app.SetReadLimit(8 << 20)

	big := protocol.Envelope{V: protocol.Version, ID: "big", To: protocol.PeerApp,
		Sealed: &protocol.Sealed{K: "epoch", B: strings.Repeat("A", 5<<20)}}
	frame, _ := json.Marshal(big)
	if err := daemon.Write(ctx, websocket.MessageText, frame); err != nil {
		t.Fatal(err)
	}
	for {
		_, data, err := app.Read(ctx)
		if err != nil {
			t.Fatalf("the big frame never arrived: %v", err)
		}
		if len(data) > 5<<20 {
			return
		}
	}
}
