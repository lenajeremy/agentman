package main

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/lenajeremy/agentman/internal/daemon"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/relay"
)

// The whole of removing a device, through a real relay: a phone pairs, the
// Mac hears of it, the Mac removes it, and it is dropped, refused coming
// back, and its notifications stop, while the other phone carries on.
func TestRemovingADeviceEndToEnd(t *testing.T) {
	server := relay.NewServer("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", "test", slog.New(slog.DiscardHandler), true)
	ts := httptest.NewServer(server.Handler())
	defer ts.Close()
	ws := "ws" + strings.TrimPrefix(ts.URL, "http")

	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	devices := daemon.NewDevices(filepath.Join(t.TempDir(), "devices.json"))
	var pairedMu sync.Mutex
	var paired []protocol.Device
	devices.OnPaired(func(device protocol.Device) {
		pairedMu.Lock()
		paired = append(paired, device)
		pairedMu.Unlock()
	})
	client := daemon.NewClient(ts.URL, "daemon-token-remove-e2e")
	online := make(chan struct{}, 4)
	client.OnStatus = func(connected bool, _ string) {
		if connected {
			online <- struct{}{}
		}
	}
	client.RemovedTokens = devices.RemovedTokens
	client.Refused = devices.Refused
	client.OnDeviceSeen = devices.Seen
	client.OnDeviceDisconnected = devices.Left
	var forgotten []string
	forget := func(tokens []string) { forgotten = append(forgotten, tokens...) }
	next := func(_ context.Context, _ string, req protocol.Request) protocol.Event {
		return protocol.Event{Type: "sessions"}
	}
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		_ = client.Run(ctx, namingDevices(next, devices))
	}()
	// The client saves devices.json as phones come and go: it stops before
	// the test's folder is removed, or a save can land while it is.
	defer func() {
		cancel()
		<-stopped
	}()
	select {
	case <-online:
	case <-ctx.Done():
		t.Fatal("the daemon never reached the relay")
	}
	local := deviceRequests(next, client, devices, ts.URL, &deviceHooks{forgetPush: forget})

	pairPhone := func(installID string) string {
		code := local(ctx, "local:1", protocol.Request{Type: protocol.ReqPairCode})
		if code.PairCode == nil {
			t.Fatalf("code: %+v", code)
		}
		body, _ := json.Marshal(map[string]string{"code": code.PairCode.Code, "deviceId": installID})
		resp, err := http.Post(ts.URL+"/pair", "application/json", strings.NewReader(string(body)))
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		var out struct {
			Token string `json:"token"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&out)
		if out.Token == "" {
			t.Fatalf("pairing: HTTP %d", resp.StatusCode)
		}
		return out.Token
	}
	connect := func(token, name string) *websocket.Conn {
		app, _, err := websocket.Dial(ctx, ws+"/ws/app", &websocket.DialOptions{
			HTTPHeader: http.Header{"Authorization": []string{"Bearer " + token}},
		})
		if err != nil {
			t.Fatal(err)
		}
		envelope, _ := protocol.NewEnvelope("hello-"+name, protocol.PeerDaemon, protocol.Request{
			Type: protocol.ReqListSessions, Device: &protocol.DeviceInfo{Name: name, Model: "iPhone", Platform: "ios"},
		})
		frame, _ := json.Marshal(envelope)
		if err := app.Write(ctx, websocket.MessageText, frame); err != nil {
			t.Fatal(err)
		}
		return app
	}

	lostToken := pairPhone("install-111111111111")
	lost := connect(lostToken, "Lost iPhone")
	defer lost.CloseNow()
	kept := connect(pairPhone("install-222222222222"), "Kept iPhone")
	defer kept.CloseNow()
	waitForDevices(t, ctx, func() bool { return len(devices.List()) == 2 }, "two phones")

	// Each pairing is heard of, by name, once it has had a moment to say it.
	deadline := time.Now().Add(10 * time.Second)
	for {
		pairedMu.Lock()
		n := len(paired)
		names := []string{}
		for _, device := range paired {
			names = append(names, device.Name)
		}
		pairedMu.Unlock()
		if n == 2 {
			joined := strings.Join(names, ",")
			if !strings.Contains(joined, "Lost iPhone") || !strings.Contains(joined, "Kept iPhone") {
				t.Fatalf("paired alerts named %q", joined)
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("heard of %d pairings, want 2", n)
		}
		time.Sleep(20 * time.Millisecond)
	}

	var lostID string
	for _, device := range devices.List() {
		if device.Name == "Lost iPhone" {
			lostID = device.ID
		}
	}
	answer := local(ctx, "local:1", protocol.Request{Type: protocol.ReqRemoveDevice, DeviceID: lostID})
	if answer.Type != protocol.EvtDevices || len(answer.Devices) != 1 || answer.Devices[0].Name != "Kept iPhone" {
		t.Fatalf("remove answered %+v", answer)
	}
	if len(forgotten) != 1 {
		t.Fatalf("notifications stopped for %v, want the lost phone's one token", forgotten)
	}

	// The lost phone is told and dropped.
	removedSeen := false
	for !removedSeen {
		_, data, err := lost.Read(ctx)
		if err != nil {
			break
		}
		removedSeen = strings.Contains(string(data), string(protocol.CtlDeviceRemoved))
	}
	if !removedSeen {
		t.Fatal("the removed phone was never told")
	}
	// And told again, and closed, coming back.
	back, _, err := websocket.Dial(ctx, ws+"/ws/app", &websocket.DialOptions{
		HTTPHeader: http.Header{"Authorization": []string{"Bearer " + lostToken}},
	})
	if err != nil {
		t.Fatal(err)
	}
	defer back.CloseNow()
	toldAgain := false
	for {
		_, data, err := back.Read(ctx)
		if err != nil {
			break
		}
		toldAgain = toldAgain || strings.Contains(string(data), string(protocol.CtlDeviceRemoved))
		if strings.Contains(string(data), "sessions") {
			t.Fatal("the removed phone heard from the Mac")
		}
	}
	if !toldAgain {
		t.Fatal("the removed phone wasn't told, coming back")
	}
	// The other phone still talks to the Mac.
	envelope, _ := protocol.NewEnvelope("still-there", protocol.PeerDaemon, protocol.Request{Type: protocol.ReqListSessions})
	frame, _ := json.Marshal(envelope)
	if err := kept.Write(ctx, websocket.MessageText, frame); err != nil {
		t.Fatal(err)
	}
	for {
		_, data, err := kept.Read(ctx)
		if err != nil {
			t.Fatalf("the kept phone lost the Mac: %v", err)
		}
		if strings.Contains(string(data), "still-there") {
			break
		}
	}

	// A device not on the list, or one already gone, can't be removed.
	if again := local(ctx, "local:1", protocol.Request{Type: protocol.ReqRemoveDevice, DeviceID: lostID}); again.Type != protocol.EvtError {
		t.Fatalf("removed twice: %+v", again)
	}
}

// Resetting pairings: the devices the relay can reach are told they were
// removed, the Mac comes back on a new account, the old devices reach
// nothing, and a phone paired afresh works.
func TestResettingPairingsEndToEnd(t *testing.T) {
	server := relay.NewServer("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", "test", slog.New(slog.DiscardHandler), true)
	ts := httptest.NewServer(server.Handler())
	defer ts.Close()
	ws := "ws" + strings.TrimPrefix(ts.URL, "http")
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()

	devices := daemon.NewDevices(filepath.Join(t.TempDir(), "devices.json"))
	client := daemon.NewClient(ts.URL, "daemon-token-before-reset")
	online := make(chan struct{}, 8)
	client.OnStatus = func(connected bool, _ string) {
		if connected {
			online <- struct{}{}
		}
	}
	client.RemovedTokens = devices.RemovedTokens
	client.Refused = devices.Refused
	client.OnDeviceSeen = devices.Seen
	client.OnDeviceDisconnected = devices.Left
	next := func(context.Context, string, protocol.Request) protocol.Event {
		return protocol.Event{Type: "sessions"}
	}
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		_ = client.Run(ctx, namingDevices(next, devices))
	}()
	// The client saves devices.json as phones come and go: it stops before
	// the test's folder is removed, or a save can land while it is.
	defer func() {
		cancel()
		<-stopped
	}()
	<-online
	var switched []string
	allPushGone := false
	hooks := &deviceHooks{
		forgetAllPush: func() { allPushGone = true },
		newIdentity:   func() (string, error) { return "daemon-token-after-reset", nil },
		switchTo:      []func(string){func(token string) { switched = append(switched, token) }},
	}
	local := deviceRequests(next, client, devices, ts.URL, hooks)

	pair := func() string {
		code := local(ctx, "local:1", protocol.Request{Type: protocol.ReqPairCode})
		if code.PairCode == nil {
			t.Fatalf("code: %+v", code)
		}
		body, _ := json.Marshal(map[string]string{"code": code.PairCode.Code, "deviceId": "install-333333333333"})
		resp, err := http.Post(ts.URL+"/pair", "application/json", strings.NewReader(string(body)))
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		var out struct {
			Token string `json:"token"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&out)
		return out.Token
	}
	dial := func(token string) *websocket.Conn {
		app, _, err := websocket.Dial(ctx, ws+"/ws/app", &websocket.DialOptions{
			HTTPHeader: http.Header{"Authorization": []string{"Bearer " + token}},
		})
		if err != nil {
			t.Fatal(err)
		}
		envelope, _ := protocol.NewEnvelope("hi", protocol.PeerDaemon, protocol.Request{Type: protocol.ReqListSessions})
		frame, _ := json.Marshal(envelope)
		_ = app.Write(ctx, websocket.MessageText, frame)
		return app
	}
	oldToken := pair()
	old := dial(oldToken)
	defer old.CloseNow()
	waitForDevices(t, ctx, func() bool { return len(devices.List()) == 1 }, "the phone")

	answer := local(ctx, "local:1", protocol.Request{Type: protocol.ReqResetPairings})
	if answer.Type != protocol.EvtDevices || len(answer.Devices) != 0 {
		t.Fatalf("reset answered %+v", answer)
	}
	if !allPushGone || len(switched) != 1 || switched[0] != "daemon-token-after-reset" {
		t.Fatalf("push cleared %v, switched %v", allPushGone, switched)
	}
	told := false
	for {
		_, data, err := old.Read(ctx)
		if err != nil {
			break
		}
		told = told || strings.Contains(string(data), string(protocol.CtlDeviceRemoved))
	}
	if !told {
		t.Fatal("the paired phone wasn't told")
	}
	<-online // back, as the new account
	if client.Account() != relay.DeriveAccount("daemon-token-after-reset") {
		t.Fatal("the Mac didn't take its new identity")
	}

	// The old pairing reaches nothing of the Mac's.
	back := dial(oldToken)
	defer back.CloseNow()
	readCtx, stop := context.WithTimeout(ctx, 2*time.Second)
	defer stop()
	for {
		_, data, err := back.Read(readCtx)
		if err != nil {
			break
		}
		if strings.Contains(string(data), "sessions") && !strings.Contains(string(data), "daemonOnline") {
			t.Fatal("the old pairing heard from the Mac after the reset")
		}
	}

	// A phone paired afresh, on the new account, works.
	fresh := dial(pair())
	defer fresh.CloseNow()
	for {
		_, data, err := fresh.Read(ctx)
		if err != nil {
			t.Fatalf("the phone paired after the reset can't reach the Mac: %v", err)
		}
		if strings.Contains(string(data), `"replyTo":"hi"`) {
			break
		}
	}
}
