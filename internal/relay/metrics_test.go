package relay

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/lenajeremy/agentman/internal/protocol"
)

func TestStatsEndpointAuthAndPrivacy(t *testing.T) {
	server, ts := newTestServer(t)

	// Disabled by default: returns 404.
	resp, err := http.Get(ts.URL + "/stats")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusNotFound {
		t.Fatalf("GET /stats without token configured = %d, want 404", resp.StatusCode)
	}

	const statsToken = "operator-stats-secret-token"
	server.EnableStats(statsToken)

	// Missing bearer token -> 401.
	resp, err = http.Get(ts.URL + "/stats")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("GET /stats without auth = %d, want 401", resp.StatusCode)
	}

	// Wrong bearer token -> 401.
	req, _ := http.NewRequest(http.MethodGet, ts.URL+"/stats", nil)
	req.Header.Set("Authorization", "Bearer wrong-token")
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("GET /stats with wrong auth = %d, want 401", resp.StatusCode)
	}

	// Connect a real account so we can assert no identifier leaks anywhere.
	const daemonToken = "privacy-check-daemon-token"
	account := DeriveAccount(daemonToken)
	daemon := dialDaemon(t, server, ts.URL, daemonToken)
	defer daemon.CloseNow()

	// Authorized JSON stats -> 200.
	req, _ = http.NewRequest(http.MethodGet, ts.URL+"/stats", nil)
	req.Header.Set("Authorization", "Bearer "+statsToken)
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	rawJSON, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /stats authorized = %d, want 200: %s", resp.StatusCode, string(rawJSON))
	}
	if strings.Contains(string(rawJSON), string(account)) || strings.Contains(string(rawJSON), string(account[:12])) {
		t.Fatalf("/stats JSON leaked account identifier: %s", string(rawJSON))
	}
	var snap StatsSnapshot
	if err := json.Unmarshal(rawJSON, &snap); err != nil {
		t.Fatalf("decode /stats JSON: %v", err)
	}
	if snap.AccountsConnected != 1 || snap.DaemonsConnected != 1 || snap.UniqueDevicesConnected != 1 {
		t.Fatalf("unexpected snapshot: %+v", snap)
	}

	// Authorized Prometheus text format -> 200.
	req, _ = http.NewRequest(http.MethodGet, ts.URL+"/stats?format=prometheus", nil)
	req.Header.Set("Authorization", "Bearer "+statsToken)
	resp, err = http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	rawProm, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /stats?format=prometheus = %d, want 200", resp.StatusCode)
	}
	prom := string(rawProm)
	for _, want := range []string{
		"agentman_relay_accounts_active 1",
		"agentman_relay_daemons_connected 1",
		"agentman_relay_devices_connected 1",
		`agentman_relay_bytes_total{direction="ws_from_daemons"}`,
	} {
		if !strings.Contains(prom, want) {
			t.Errorf("prometheus output missing %q:\n%s", want, prom)
		}
	}
	if strings.Contains(prom, string(account[:12])) {
		t.Fatalf("prometheus output leaked account identifier")
	}
}

func TestStatsTracksAccountsUniqueDevicesAndBytes(t *testing.T) {
	server, ts := newTestServer(t)

	// Account A: 1 daemon + 2 concurrent sockets from the SAME phone install + 1 socket from a second phone.
	const tokenA = "daemon-token-account-a"
	accountA := DeriveAccount(tokenA)
	daemonA := dialDaemon(t, server, ts.URL, tokenA)
	defer daemonA.CloseNow()

	// Two pairings from the same install id share the same pairing hash (1 unique app device).
	phone1TokA, err := MintDeviceToken(testSecret, accountA, "install-phone-one-12345:nonce1")
	if err != nil {
		t.Fatal(err)
	}
	phone1TokB, err := MintDeviceToken(testSecret, accountA, "install-phone-one-12345:nonce2")
	if err != nil {
		t.Fatal(err)
	}
	// A distinct second phone install.
	phone2Tok, err := MintDeviceToken(testSecret, accountA, "install-phone-two-67890:nonce3")
	if err != nil {
		t.Fatal(err)
	}

	app1a := dialMetricsApp(t, ts.URL, phone1TokA)
	defer app1a.CloseNow()
	app1b := dialMetricsApp(t, ts.URL, phone1TokB)
	defer app1b.CloseNow()
	app2 := dialMetricsApp(t, ts.URL, phone2Tok)
	defer app2.CloseNow()

	// Drain initial hellos so all apps are registered on the hub.
	for _, c := range []*websocket.Conn{app1a, app1b, app2} {
		readMetricsEnvelope(t, c)
	}

	// Account B: 1 daemon only.
	const tokenB = "daemon-token-account-b"
	daemonB := dialDaemon(t, server, ts.URL, tokenB)

	// Exercise pairing code creation + failed redeem + successful redeem.
	codeReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/pair/code", nil)
	codeReq.Header.Set("Authorization", "Bearer "+tokenA)
	codeResp, err := http.DefaultClient.Do(codeReq)
	if err != nil {
		t.Fatal(err)
	}
	var minted struct {
		Code string `json:"code"`
	}
	_ = json.NewDecoder(codeResp.Body).Decode(&minted)
	codeResp.Body.Close()

	badResp, err := http.Post(ts.URL+"/pair", "application/json", strings.NewReader(`{"code":"0000000000"}`))
	if err != nil {
		t.Fatal(err)
	}
	badResp.Body.Close()

	goodResp, err := http.Post(ts.URL+"/pair", "application/json", strings.NewReader(`{"code":"`+minted.Code+`","deviceId":"install-phone-three-99999"}`))
	if err != nil {
		t.Fatal(err)
	}
	goodResp.Body.Close()

	// Send one frame from daemon A -> fanned out to all 3 app sockets.
	daemonFrame := mustMarshalEnvelope(t, protocol.PeerApp, map[string]string{"type": "ping", "msg": "hello-apps"})
	if err := daemonA.Write(context.Background(), websocket.MessageText, daemonFrame); err != nil {
		t.Fatal(err)
	}
	for _, c := range []*websocket.Conn{app1a, app1b, app2} {
		readMetricsEnvelope(t, c)
	}

	// Send one frame from app2 -> daemon A.
	appFrame := mustMarshalEnvelope(t, protocol.PeerDaemon, map[string]string{"type": "sessions"})
	if err := app2.Write(context.Background(), websocket.MessageText, appFrame); err != nil {
		t.Fatal(err)
	}
	// Drain daemon A until our request arrives (skipping paired notice).
	for {
		env := readMetricsEnvelope(t, daemonA)
		if env.To == protocol.PeerDaemon {
			break
		}
	}

	// Upload and fetch a PNG image (minimal valid PNG header).
	pngBytes := []byte("\x89PNG\r\n\x1a\n" + strings.Repeat("x", 120))
	upReq, _ := http.NewRequest(http.MethodPost, ts.URL+"/upload", bytes.NewReader(pngBytes))
	upReq.Header.Set("Authorization", "Bearer "+phone2Tok)
	upResp, err := http.DefaultClient.Do(upReq)
	if err != nil {
		t.Fatal(err)
	}
	var uploaded struct {
		ID string `json:"id"`
	}
	_ = json.NewDecoder(upResp.Body).Decode(&uploaded)
	upResp.Body.Close()
	if upResp.StatusCode != http.StatusOK || uploaded.ID == "" {
		t.Fatalf("upload failed: status=%d id=%q", upResp.StatusCode, uploaded.ID)
	}

	fetchReq, _ := http.NewRequest(http.MethodGet, ts.URL+"/upload/"+uploaded.ID, nil)
	fetchReq.Header.Set("Authorization", "Bearer "+tokenA)
	fetchResp, err := http.DefaultClient.Do(fetchReq)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = io.ReadAll(fetchResp.Body)
	fetchResp.Body.Close()
	if fetchResp.StatusCode != http.StatusOK {
		t.Fatalf("upload fetch failed: status=%d", fetchResp.StatusCode)
	}

	snap := server.Stats()
	if snap.AccountsConnected != 2 {
		t.Errorf("AccountsConnected = %d, want 2", snap.AccountsConnected)
	}
	if snap.DaemonsConnected != 2 {
		t.Errorf("DaemonsConnected = %d, want 2", snap.DaemonsConnected)
	}
	if snap.AppsConnected != 3 {
		t.Errorf("AppsConnected = %d, want 3", snap.AppsConnected)
	}
	if snap.UniqueAppDevicesConnected != 2 {
		t.Errorf("UniqueAppDevicesConnected = %d, want 2 (2 sockets from phone1 + 1 from phone2)", snap.UniqueAppDevicesConnected)
	}
	if snap.UniqueDevicesConnected != 4 {
		t.Errorf("UniqueDevicesConnected = %d, want 4 (2 daemons + 2 unique app devices)", snap.UniqueDevicesConnected)
	}
	if snap.Bytes.WSFromDaemons != int64(len(daemonFrame)) {
		t.Errorf("WSFromDaemons = %d, want %d", snap.Bytes.WSFromDaemons, len(daemonFrame))
	}
	if snap.Bytes.WSToApps != int64(3*len(daemonFrame)) {
		t.Errorf("WSToApps = %d, want %d", snap.Bytes.WSToApps, 3*len(daemonFrame))
	}
	if snap.Bytes.WSFromApps != int64(len(appFrame)) {
		t.Errorf("WSFromApps = %d, want %d", snap.Bytes.WSFromApps, len(appFrame))
	}
	if snap.Bytes.WSToDaemons <= 0 {
		t.Errorf("WSToDaemons = %d, want > 0", snap.Bytes.WSToDaemons)
	}
	if snap.Bytes.UploadIn != int64(len(pngBytes)) || snap.Bytes.UploadOut != int64(len(pngBytes)) {
		t.Errorf("Upload bytes = in:%d out:%d, want %d each", snap.Bytes.UploadIn, snap.Bytes.UploadOut, len(pngBytes))
	}
	if snap.Bytes.Total != snap.Bytes.TotalIn+snap.Bytes.TotalOut {
		t.Errorf("Bytes.Total = %d, want TotalIn+TotalOut (%d)", snap.Bytes.Total, snap.Bytes.TotalIn+snap.Bytes.TotalOut)
	}
	if snap.Frames.FromDaemons != 1 || snap.Frames.FromApps != 1 || snap.Frames.Total != 2 {
		t.Errorf("Frames = %+v, want 1 from daemon, 1 from app", snap.Frames)
	}
	if snap.Events.PairingsCreated != 1 || snap.Events.PairingsRedeemed != 1 || snap.Events.PairingsFailed != 1 {
		t.Errorf("Pairings = created:%d redeemed:%d failed:%d, want 1/1/1",
			snap.Events.PairingsCreated, snap.Events.PairingsRedeemed, snap.Events.PairingsFailed)
	}
	if snap.Events.Uploads != 1 {
		t.Errorf("Uploads = %d, want 1", snap.Events.Uploads)
	}

	// Disconnect daemon B: live count drops to 1, 24h active stays 2.
	daemonB.CloseNow()
	deadline := time.Now().Add(3 * time.Second)
	for server.Stats().DaemonsConnected != 1 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	after := server.Stats()
	if after.AccountsConnected != 1 || after.AccountsActive24h != 2 || after.UniqueDevicesActive24h != 4 {
		t.Errorf("after disconnect: connected=%d acc24h=%d dev24h=%d, want 1/2/4",
			after.AccountsConnected, after.AccountsActive24h, after.UniqueDevicesActive24h)
	}
}

func TestStatsRollingWindowsAndLongLivedSockets(t *testing.T) {
	now := time.Date(2026, 12, 11, 12, 0, 0, 0, time.UTC)
	server := NewServer(testSecret, "test", slog.New(slog.NewTextHandler(io.Discard, nil)), false)
	server.metrics.now = func() time.Time { return now }
	server.metrics.startedAt = now

	// Account 1 stays connected for days; Account 2 connects then leaves.
	conn1 := &noopConn{}
	server.hub.AddDaemon("acc1", conn1)
	server.metrics.recordDaemonConnect("acc1")

	server.metrics.recordDaemonConnect("acc2")

	// Move 25 hours ahead: acc2 leaves 24h window but remains in 7d; acc1 stays in both.
	now = now.Add(25 * time.Hour)
	snap := server.Stats()
	if snap.AccountsConnected != 1 || snap.AccountsActive24h != 1 || snap.AccountsActive7d != 2 {
		t.Fatalf("at +25h: connected=%d 24h=%d 7d=%d, want 1/1/2",
			snap.AccountsConnected, snap.AccountsActive24h, snap.AccountsActive7d)
	}

	// Move 8 days ahead: acc2 expires from 7d; long-lived acc1 still counted.
	now = now.Add(8 * 24 * time.Hour)
	snap = server.Stats()
	if snap.AccountsConnected != 1 || snap.AccountsActive24h != 1 || snap.AccountsActive7d != 1 {
		t.Fatalf("at +8d: connected=%d 24h=%d 7d=%d, want 1/1/1",
			snap.AccountsConnected, snap.AccountsActive24h, snap.AccountsActive7d)
	}
}

func TestTelemetryExportsOTLPAndPierEvents(t *testing.T) {
	var (
		mu          sync.Mutex
		otlpHeaders http.Header
		otlpBodies  [][]byte
		pierAuths   []string
		pierBatches [][]pierEvent
	)

	sink := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		mu.Lock()
		defer mu.Unlock()
		switch r.URL.Path {
		case "/otlp/v1/metrics":
			otlpHeaders = r.Header.Clone()
			otlpBodies = append(otlpBodies, body)
			w.Header().Set("Content-Type", "application/json")
			_, _ = io.WriteString(w, "{}")
		case "/api/events":
			pierAuths = append(pierAuths, r.Header.Get("Authorization"))
			var batch []pierEvent
			if err := json.Unmarshal(body, &batch); err != nil {
				http.Error(w, err.Error(), http.StatusBadRequest)
				return
			}
			pierBatches = append(pierBatches, batch)
			w.WriteHeader(http.StatusAccepted)
			_, _ = io.WriteString(w, `{"accepted":3}`)
		default:
			http.NotFound(w, r)
		}
	}))
	defer sink.Close()

	logs := &lockedBuffer{}
	logger := slog.New(slog.NewTextHandler(logs, nil))
	server := NewServer(testSecret, "v1.2.3", logger, false)

	const secretAccount = AccountID("deadbeef1234567890abcdef12345678")
	server.hub.AddDaemon(secretAccount, &noopConn{})
	server.metrics.recordDaemonConnect(secretAccount)
	server.metrics.wsBytesFromDaemons.Add(4096)
	server.metrics.wsBytesToApps.Add(4096)
	server.metrics.framesFromDaemons.Add(3)

	ctx, cancel := context.WithCancel(context.Background())
	tel := StartTelemetry(ctx, server, logger, TelemetryConfig{
		OTLPEndpoint:    sink.URL + "/otlp",
		OTLPHeaders:     parseOTLPHeaders("Authorization=Bearer%20otel-tok-123"),
		ServiceName:     "agentman-relay",
		OTLPInterval:    40 * time.Millisecond,
		PierEventsURL:   sink.URL + "/api/events",
		PierEventsToken: "pier_ev_agentman-relay.production.sig",
		ReportInterval:  60 * time.Millisecond,
	})

	// Wait for at least one periodic Pier report + OTLP push, then add more bytes
	// and stop so the final flush records the second delta cleanly.
	deadline := time.Now().Add(3 * time.Second)
	for {
		mu.Lock()
		ready := len(otlpBodies) >= 1 && len(pierBatches) >= 1
		mu.Unlock()
		if ready || time.Now().After(deadline) {
			break
		}
		time.Sleep(15 * time.Millisecond)
	}
	server.metrics.wsBytesFromApps.Add(1024)
	cancel()
	tel.Wait()

	mu.Lock()
	defer mu.Unlock()

	if len(otlpBodies) == 0 {
		t.Fatal("expected at least one OTLP metrics export")
	}
	if got := otlpHeaders.Get("Authorization"); got != "Bearer otel-tok-123" {
		t.Errorf("OTLP Authorization header = %q, want %q", got, "Bearer otel-tok-123")
	}
	otlpText := string(otlpBodies[len(otlpBodies)-1])
	for _, want := range []string{
		`"agentman_relay_accounts_active"`,
		`"agentman_relay_devices_connected"`,
		`"agentman_relay_bytes_total"`,
		`"ws_from_daemons"`,
	} {
		if !strings.Contains(otlpText, want) {
			t.Errorf("OTLP payload missing %s", want)
		}
	}
	if strings.Contains(otlpText, string(secretAccount[:12])) {
		t.Fatal("OTLP payload leaked account id")
	}

	if len(pierBatches) < 2 {
		t.Fatalf("expected at least 2 Pier event batches (periodic + shutdown flush), got %d", len(pierBatches))
	}
	if pierAuths[0] != "Bearer pier_ev_agentman-relay.production.sig" {
		t.Errorf("Pier events auth = %q", pierAuths[0])
	}
	for _, batch := range pierBatches {
		if len(batch) != 3 {
			t.Fatalf("expected 3 events per batch, got %d", len(batch))
		}
		for _, ev := range batch {
			if len(ev.Props) > 20 {
				t.Errorf("event %q has %d props (max 20)", ev.Name, len(ev.Props))
			}
		}
	}
	// First batch carries initial 8192 bytes; final shutdown flush carries the 1024 byte delta.
	firstBytes := pierBatches[0][2].Value
	lastBytes := pierBatches[len(pierBatches)-1][2].Value
	if firstBytes != 8192 {
		t.Errorf("first batch relay_bytes = %v, want 8192", firstBytes)
	}
	if lastBytes != 1024 {
		t.Errorf("shutdown flush relay_bytes delta = %v, want 1024", lastBytes)
	}

	// Logs contain aggregate stats and zero account IDs.
	logText := logs.String()
	if !strings.Contains(logText, "relay stats") {
		t.Errorf("expected structured 'relay stats' log line, got:\n%s", logText)
	}
	if strings.Contains(logText, string(secretAccount[:12])) {
		t.Fatalf("stats logs leaked account id:\n%s", logText)
	}
}

func mustMarshalEnvelope(t *testing.T, to protocol.Peer, payload any) []byte {
	t.Helper()
	env, err := protocol.NewEnvelope("test-frame", to, payload)
	if err != nil {
		t.Fatal(err)
	}
	raw, err := json.Marshal(env)
	if err != nil {
		t.Fatal(err)
	}
	return raw
}

func dialMetricsApp(t *testing.T, base, token string) *websocket.Conn {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	ws, _, err := websocket.Dial(ctx, wsAddr(base)+"/ws/app", &websocket.DialOptions{
		HTTPHeader: http.Header{"Authorization": []string{"Bearer " + token}},
	})
	if err != nil {
		t.Fatalf("app dial: %v", err)
	}
	t.Cleanup(func() { ws.CloseNow() })
	return ws
}

func readMetricsEnvelope(t *testing.T, ws *websocket.Conn) protocol.Envelope {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_, raw, err := ws.Read(ctx)
	if err != nil {
		t.Fatalf("ws read: %v", err)
	}
	var env protocol.Envelope
	if err := json.Unmarshal(raw, &env); err != nil {
		t.Fatalf("decode envelope: %v", err)
	}
	return env
}

type noopConn struct{}

func (f *noopConn) Send([]byte) error { return nil }
func (f *noopConn) Close() error      { return nil }
