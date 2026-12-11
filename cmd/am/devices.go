package main

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/daemon"
	"github.com/lenajeremy/agentman/internal/protocol"
)

type handler = func(context.Context, string, protocol.Request) protocol.Event

// deviceRequests answers Agentman for Mac about devices: a code for
// connecting a new one, and the list. Only the Mac's own socket reaches it,
// so a device can't let another in or see the rest.
// deviceHooks are what removing devices and resetting pairings reach past
// the devices themselves.
type deviceHooks struct {
	// forgetPush stops removed phones' notifications; forgetAllPush every
	// phone's.
	forgetPush    func([]string)
	forgetAllPush func()
	// newIdentity gives the Mac a new relay identity and returns it.
	newIdentity func() (string, error)
	// switchTo are told the new identity, each a user of the relay.
	switchTo []func(string)
	// secure seals for this Mac: its key goes in a QR code, its group key
	// is replaced when a device goes, and its key when every pairing does.
	secure *daemon.Secure
	// relayFixedBy names the flag or variable that chose the relay, when
	// the Mac app can't change it; saveRelay keeps the one it chooses.
	relayFixedBy string
	saveRelay    func(string) error
	// checkRelay asks a relay whether it answers; nil asks over HTTP.
	checkRelay func(string) protocol.RelayInfo
}

func deviceRequests(next handler, client *daemon.Client, devices *daemon.Devices, relayURL string, hooks *deviceHooks) handler {
	if hooks == nil {
		hooks = &deviceHooks{}
	}
	var mu sync.Mutex
	var pendingRelay string
	return func(ctx context.Context, from string, req protocol.Request) protocol.Event {
		switch req.Type {
		case protocol.ReqPairCode:
			if client == nil {
				return protocol.Event{Type: protocol.EvtError, Error: "Connecting a device needs the relay, and this daemon runs without it."}
			}
			control, err := client.PairCode(ctx)
			if errors.Is(err, daemon.ErrNoRelay) {
				return protocol.Event{Type: protocol.EvtError, Error: "Agentman can't reach the relay right now. Check the internet connection and try again."}
			}
			if err != nil {
				return protocol.Event{Type: protocol.EvtError, Error: "The relay couldn't give a code: " + err.Error() + "."}
			}
			link := PairingURL(relayURL, control.Token)
			if hooks.secure != nil {
				// The QR code carries this Mac's key and a secret the relay
				// never sees: a phone that scans it seals from the start.
				macKey, secret := hooks.secure.NewPairing(control.Code, control.Token, time.UnixMilli(control.ExpiresAt))
				link = SealedPairingURL(link, macKey, secret)
			}
			return protocol.Event{Type: protocol.EvtPairCode, PairCode: &protocol.PairCode{
				Code: control.Code, URL: link, ExpiresAt: control.ExpiresAt,
			}}
		case protocol.ReqDevices:
			return protocol.Event{Type: protocol.EvtDevices, Devices: devices.List()}
		case protocol.ReqRemoveDevice:
			mu.Lock()
			defer mu.Unlock()
			return removeDevice(req.DeviceID, client, devices, hooks)
		case protocol.ReqResetPairings:
			mu.Lock()
			defer mu.Unlock()
			return resetPairings(client, devices, hooks)
		case protocol.ReqRelay:
			return relayInfo(relayURL, hooks.relayFixedBy)
		case protocol.ReqCheckRelay:
			info := check(ctx, hooks, req.RelayURL)
			return protocol.Event{Type: protocol.EvtRelay, Relay: &info}
		case protocol.ReqSetRelay:
			if hooks.saveRelay == nil {
				return protocol.Event{Type: protocol.EvtError, Error: "Switching the relay needs am serve to be this Mac's own."}
			}
			mu.Lock()
			defer mu.Unlock()
			return setRelay(ctx, req, relayURL, hooks.relayFixedBy, &pendingRelay,
				func(url string) protocol.RelayInfo { return check(ctx, hooks, url) },
				hooks.saveRelay, client, devices, hooks)
		}
		return next(ctx, from, req)
	}
}

// namingDevices keeps what a device says about itself, as it connects or
// registers for notifications, then answers as before.
func namingDevices(next handler, devices *daemon.Devices) handler {
	return func(ctx context.Context, from string, req protocol.Request) protocol.Event {
		if req.Device != nil {
			devices.Named(from, *req.Device)
		}
		return next(ctx, from, req)
	}
}

// removeDevice cuts a device off: its tokens removed here, the relay told
// to refuse them and drop it if connected, and its notifications stopped.
func removeDevice(id string, client *daemon.Client, devices *daemon.Devices, hooks *deviceHooks) protocol.Event {
	tokens, all, err := devices.Remove(id)
	if errors.Is(err, daemon.ErrUnknownDevice) || errors.Is(err, daemon.ErrNoTokens) {
		return protocol.Event{Type: protocol.EvtError, Error: err.Error() + "."}
	}
	if err != nil {
		return protocol.Event{Type: protocol.EvtError, Error: "Couldn't remove it: " + err.Error() + "."}
	}
	if hooks.forgetPush != nil {
		hooks.forgetPush(tokens)
	}
	if client != nil {
		// Not connected: the list goes with the next connection, before
		// anything else.
		_ = client.SendRemoved(all)
	}
	if hooks.secure != nil {
		// A new group key, so nothing sent from now on is any use to the
		// removed phone, should it have it; the others open sessions again.
		hooks.secure.Rotate()
		if client != nil {
			_ = client.SendUnsealed(protocol.Event{Type: protocol.EvtE2EReopen})
		}
	}
	return protocol.Event{Type: protocol.EvtDevices, Devices: devices.List()}
}

// resetPairings gives the Mac a new identity on the relay, which is a new
// account: every device paired with the old one has nothing left to reach,
// including any this Mac never saw again and so can't remove one by one.
// The devices the relay can reach are told first, so they say they were
// removed rather than offline.
func resetPairings(client *daemon.Client, devices *daemon.Devices, hooks *deviceHooks) protocol.Event {
	if hooks.newIdentity == nil {
		return protocol.Event{Type: protocol.EvtError, Error: "Resetting pairings needs am serve to be this Mac's own."}
	}
	if client != nil {
		_ = client.SendRemoved(devices.AllTokens())
		client.Drain(2 * time.Second)
	}
	token, err := hooks.newIdentity()
	if err != nil {
		return protocol.Event{Type: protocol.EvtError, Error: "Couldn't make a new identity: " + err.Error() + "."}
	}
	devices.ForgetAll()
	if hooks.forgetAllPush != nil {
		hooks.forgetAllPush()
	}
	if hooks.secure != nil {
		// A new key too: a QR code made before shows one no phone can open
		// a session with.
		if err := hooks.secure.NewIdentity(); err != nil {
			return protocol.Event{Type: protocol.EvtError, Error: "Couldn't make a new key: " + err.Error() + "."}
		}
	}
	for _, switchTo := range hooks.switchTo {
		switchTo(token)
	}
	if client != nil {
		client.SetToken(token)
	}
	return protocol.Event{Type: protocol.EvtDevices, Devices: devices.List()}
}

// check asks a relay whether it answers, as the hooks say to.
func check(ctx context.Context, hooks *deviceHooks, url string) protocol.RelayInfo {
	if hooks.checkRelay != nil {
		return hooks.checkRelay(url)
	}
	return checkRelay(ctx, relayCheckClient, url)
}
