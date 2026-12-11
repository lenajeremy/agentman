package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/lenajeremy/agentman/internal/daemon"
	"github.com/lenajeremy/agentman/internal/hook"
	"github.com/lenajeremy/agentman/internal/protocol"
)

// relayCheckTimeout bounds a check, so a typo'd address doesn't keep the
// Mac app's form waiting.
const relayCheckTimeout = 6 * time.Second

// relayCheckClient probes /health without following redirects: a redirecting
// host can't accept the daemon's WebSocket upgrade and shouldn't be mistaken
// for a relay (or used to bounce a probe to another address).
var relayCheckClient = &http.Client{
	CheckRedirect: func(*http.Request, []*http.Request) error {
		return http.ErrUseLastResponse
	},
}

// relayHealth is what a relay's /health says. Checking storage == "none"
// distinguishes an Agentman relay from unrelated services (including the
// daemon's own local hook server) that also answer /health with status "ok".
type relayHealth struct {
	Status  string `json:"status"`
	Version string `json:"version"`
	Storage string `json:"storage"`
}

// relayInfo answers ReqRelay: the relay in use, and what chose it when the
// Mac app can't change it.
func relayInfo(current, fixedBy string) protocol.Event {
	info := protocol.RelayInfo{URL: current, FixedBy: fixedBy}
	if current == "" {
		info.Off = true
	} else {
		info.Default = sameRelay(current, DefaultRelay)
	}
	return protocol.Event{Type: protocol.EvtRelay, Relay: &info}
}

// checkRelay asks raw's /health whether it is an Agentman relay. The answer
// carries the address as the daemon would use it.
func checkRelay(ctx context.Context, client *http.Client, raw string) protocol.RelayInfo {
	url, err := normalizeRelayURL(raw)
	if err != nil {
		return protocol.RelayInfo{URL: strings.TrimSpace(raw), Error: sentence(err.Error())}
	}
	if client == nil {
		client = relayCheckClient
	}
	info := protocol.RelayInfo{URL: url, Default: sameRelay(url, DefaultRelay)}
	ctx, cancel := context.WithTimeout(ctx, relayCheckTimeout)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, url+"/health", nil)
	if err != nil {
		info.Error = sentence(err.Error())
		return info
	}
	response, err := client.Do(request)
	if err != nil {
		info.Error = "Couldn't reach this server."
		return info
	}
	defer response.Body.Close()
	var health relayHealth
	body, _ := io.ReadAll(io.LimitReader(response.Body, 16<<10))
	if response.StatusCode != http.StatusOK || json.Unmarshal(body, &health) != nil ||
		health.Status != "ok" || health.Storage != "none" {
		info.Error = "Server responded, but it isn't an Agentman relay."
		return info
	}
	info.OK = true
	info.Version = health.Version
	return info
}

// setRelay answers ReqSetRelay: the relay is checked, the choice is saved for
// the next start (which the Mac app makes at once), and the devices paired on
// the current relay are let go (their pairing can't move).
func setRelay(ctx context.Context, req protocol.Request, current, fixedBy string, pending *string,
	check func(string) protocol.RelayInfo, save func(string) error,
	client *daemon.Client, devices *daemon.Devices, hooks *deviceHooks) protocol.Event {
	if fixedBy != "" {
		return protocol.Event{Type: protocol.EvtError, Error: fmt.Sprintf("Relay is set by %s. Change it there.", fixedBy)}
	}
	target := strings.TrimSpace(req.RelayURL)
	if target == "" {
		target = DefaultRelay
	}
	info := check(target)
	if !info.OK {
		reason := strings.TrimSuffix(info.Error, ".")
		if reason == "" {
			return protocol.Event{Type: protocol.EvtError, Error: "Can't use this relay."}
		}
		reason = strings.ToLower(reason[:1]) + reason[1:]
		return protocol.Event{Type: protocol.EvtError, Error: "Can't use this relay: " + reason + "."}
	}
	saved := info.URL
	if info.Default {
		saved = ""
	}
	if current != "" && sameRelay(info.URL, current) {
		// If an earlier switch in this process saved another relay and the
		// daemon wasn't restarted yet, put config.json back to the live one.
		if pending != nil && *pending != "" {
			if err := save(saved); err != nil {
				return protocol.Event{Type: protocol.EvtError, Error: "Couldn't save relay setting: " + err.Error() + "."}
			}
			*pending = ""
		}
		return relayInfo(current, "")
	}
	if devices != nil && (hooks == nil || hooks.newIdentity == nil) {
		return protocol.Event{Type: protocol.EvtError, Error: "Resetting pairings requires a local am serve daemon."}
	}
	// Save before letting pairings go, so a write failure leaves existing
	// pairings untouched; roll back if resetting pairings fails.
	previous := current
	if previous == "" || sameRelay(previous, DefaultRelay) {
		previous = ""
	}
	if err := save(saved); err != nil {
		return protocol.Event{Type: protocol.EvtError, Error: "Couldn't save relay setting: " + err.Error() + "."}
	}
	// A new identity even with no device listed: one this Mac lost track
	// of mustn't come back if it returns to the old relay.
	if devices != nil {
		if reset := resetPairings(client, devices, hooks); reset.Type == protocol.EvtError {
			_ = save(previous)
			return reset
		}
	}
	if pending != nil {
		*pending = info.URL
	}
	return protocol.Event{Type: protocol.EvtRelay, Relay: &info}
}

// saveRelay keeps the relay chosen in Agentman for Mac in config.json.
func saveRelay(configHome, url string) error {
	cfg, err := hook.LoadConfig(configHome)
	if err != nil {
		return err
	}
	cfg.Relay = url
	return hook.SaveConfig(configHome, cfg)
}

// sameRelay compares two spellings of a relay's address.
func sameRelay(a, b string) bool {
	left, errA := normalizeRelayURL(a)
	right, errB := normalizeRelayURL(b)
	return errA == nil && errB == nil && strings.EqualFold(left, right)
}

// sentence makes an error read as one: capitalised, with a full stop.
func sentence(text string) string {
	text = strings.TrimSpace(text)
	if text == "" {
		return text
	}
	text = strings.ToUpper(text[:1]) + text[1:]
	if !strings.HasSuffix(text, ".") {
		text += "."
	}
	return text
}
