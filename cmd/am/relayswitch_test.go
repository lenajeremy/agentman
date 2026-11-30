package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"testing"

	"github.com/lenajeremy/agentman/internal/daemon"
	"github.com/lenajeremy/agentman/internal/protocol"
)

func TestTheRelayChosenOnTheMacComesAfterTheFlagAndTheVariable(t *testing.T) {
	t.Setenv(relayEnv, "")
	if url, by := chooseRelay("", ""); url != DefaultRelay || by != "" {
		t.Fatalf("nothing chosen: %q %q", url, by)
	}
	if url, by := chooseRelay("", "https://mine.example.com"); url != "https://mine.example.com" || by != "" {
		t.Fatalf("chosen on the Mac: %q %q, want it, changeable", url, by)
	}
	t.Setenv(relayEnv, "https://env.example.com")
	if url, by := chooseRelay("", "https://mine.example.com"); url != "https://env.example.com" || by != relayEnv {
		t.Fatalf("the variable wins: %q %q", url, by)
	}
	if url, by := chooseRelay("https://flag.example.com", "https://mine.example.com"); url != "https://flag.example.com" || by != "the -relay flag" {
		t.Fatalf("the flag wins: %q %q", url, by)
	}
}

func TestCheckingARelay(t *testing.T) {
	relay := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/health" {
			_, _ = w.Write([]byte(`{"status":"ok","version":"0.51.1","storage":"none"}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer relay.Close()
	notRelay := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`<html>hello</html>`))
	}))
	defer notRelay.Close()

	ok := checkRelay(context.Background(), relay.Client(), relay.URL)
	if !ok.OK || ok.Version != "0.51.1" || ok.Error != "" {
		t.Fatalf("a relay: %+v", ok)
	}
	if other := checkRelay(context.Background(), notRelay.Client(), notRelay.URL); other.OK || !strings.Contains(other.Error, "not as an Agentman relay") {
		t.Fatalf("not a relay: %+v", other)
	}
	if gone := checkRelay(context.Background(), http.DefaultClient, "http://127.0.0.1:1"); gone.OK || gone.Error != "It doesn't answer." {
		t.Fatalf("nothing there: %+v", gone)
	}
	if bad := checkRelay(context.Background(), http.DefaultClient, "ftp://relay.example.com"); bad.OK || bad.Error == "" {
		t.Fatalf("not an address: %+v", bad)
	}
}

func TestSwitchingTheRelayLetsThePairedDevicesGoAndSavesIt(t *testing.T) {
	devices := daemon.NewDevices(filepath.Join(t.TempDir(), "devices.json"))
	devices.Named("phone", protocol.DeviceInfo{Name: "iPhone"})
	newIdentities := 0
	var saved []string
	hooks := &deviceHooks{
		newIdentity: func() (string, error) { newIdentities++; return "new-token", nil },
		saveRelay:   func(url string) error { saved = append(saved, url); return nil },
		checkRelay: func(url string) protocol.RelayInfo {
			normal, _ := normalizeRelayURL(url)
			if strings.Contains(url, "down") {
				return protocol.RelayInfo{URL: normal, Error: "It doesn't answer."}
			}
			return protocol.RelayInfo{URL: normal, OK: true, Default: sameRelay(normal, DefaultRelay)}
		},
	}
	local := deviceRequests(nil, nil, devices, DefaultRelay, hooks)
	ask := func(req protocol.Request) protocol.Event { return local(context.Background(), "local:1", req) }

	if info := ask(protocol.Request{Type: protocol.ReqRelay}); info.Relay == nil || !info.Relay.Default || info.Relay.URL != DefaultRelay {
		t.Fatalf("relay: %+v", info.Relay)
	}
	if down := ask(protocol.Request{Type: protocol.ReqSetRelay, RelayURL: "relay.down.example"}); down.Type != protocol.EvtError || down.Error != "That relay can't be used: it doesn't answer." || len(saved) != 0 {
		t.Fatalf("a relay that doesn't answer isn't switched to: %+v %v", down, saved)
	}
	if same := ask(protocol.Request{Type: protocol.ReqSetRelay, RelayURL: ""}); same.Type != protocol.EvtRelay || len(saved) != 0 || newIdentities != 0 {
		t.Fatalf("the relay in use: nothing to do: %+v %v", same, saved)
	}
	switched := ask(protocol.Request{Type: protocol.ReqSetRelay, RelayURL: "relay.mycompany.dev"})
	if switched.Type != protocol.EvtRelay || switched.Relay.URL != "https://relay.mycompany.dev" {
		t.Fatalf("switched: %+v", switched)
	}
	if len(saved) != 1 || saved[0] != "https://relay.mycompany.dev" {
		t.Fatalf("saved %v", saved)
	}
	if newIdentities != 1 || len(devices.List()) != 0 {
		t.Fatalf("paired devices let go: identities %d, devices %v", newIdentities, devices.List())
	}

	// Back to Agentman's, from a custom relay: saved as nothing.
	back := deviceRequests(nil, nil, devices, "https://relay.mycompany.dev", hooks)
	if done := back(context.Background(), "local:1", protocol.Request{Type: protocol.ReqSetRelay}); done.Type != protocol.EvtRelay || saved[len(saved)-1] != "" {
		t.Fatalf("back to Agentman's: %+v %v", done, saved)
	}

	// Chosen by the flag or the variable: the Mac app can't change it.
	hooks.relayFixedBy = relayEnv
	fixed := deviceRequests(nil, nil, devices, DefaultRelay, hooks)
	if refused := fixed(context.Background(), "local:1", protocol.Request{Type: protocol.ReqSetRelay, RelayURL: "relay.mycompany.dev"}); refused.Type != protocol.EvtError || !strings.Contains(refused.Error, relayEnv) {
		t.Fatalf("fixed: %+v", refused)
	}
	if info := fixed(context.Background(), "local:1", protocol.Request{Type: protocol.ReqRelay}); info.Relay.FixedBy != relayEnv {
		t.Fatalf("says what fixed it: %+v", info.Relay)
	}
}

func TestSavingTheRelayKeepsTheRestOfTheConfig(t *testing.T) {
	home := t.TempDir()
	if err := saveRelay(home, "https://relay.mycompany.dev"); err != nil {
		t.Fatal(err)
	}
	if got := savedRelay(home); got != "https://relay.mycompany.dev" {
		t.Fatalf("saved %q", got)
	}
	if err := saveRelay(home, ""); err != nil || savedRelay(home) != "" {
		t.Fatalf("cleared: %v %q", err, savedRelay(home))
	}
}
