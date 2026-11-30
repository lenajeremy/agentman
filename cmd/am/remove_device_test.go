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
	go func() { _ = client.Run(ctx, namingDevices(next, devices)) }()
	select {
	case <-online:
	case <-ctx.Done():
		t.Fatal("the daemon never reached the relay")
	}
	local := deviceRequests(next, client, devices, ts.URL, forget)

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
