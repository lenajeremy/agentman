package main

import (
	"context"
	"errors"

	"github.com/lenajeremy/agentman/internal/daemon"
	"github.com/lenajeremy/agentman/internal/protocol"
)

type handler = func(context.Context, string, protocol.Request) protocol.Event

// deviceRequests answers Agentman for Mac about devices: a code for
// connecting a new one, and the list. Only the Mac's own socket reaches it,
// so a device can't let another in or see the rest.
func deviceRequests(next handler, client *daemon.Client, devices *daemon.Devices, relayURL string, forgetPush func([]string)) handler {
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
			return protocol.Event{Type: protocol.EvtPairCode, PairCode: &protocol.PairCode{
				Code: control.Code, URL: PairingURL(relayURL, control.Token), ExpiresAt: control.ExpiresAt,
			}}
		case protocol.ReqDevices:
			return protocol.Event{Type: protocol.EvtDevices, Devices: devices.List()}
		case protocol.ReqRemoveDevice:
			return removeDevice(req.DeviceID, client, devices, forgetPush)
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
func removeDevice(id string, client *daemon.Client, devices *daemon.Devices, forgetPush func([]string)) protocol.Event {
	tokens, all, err := devices.Remove(id)
	if errors.Is(err, daemon.ErrUnknownDevice) || errors.Is(err, daemon.ErrNoTokens) {
		return protocol.Event{Type: protocol.EvtError, Error: err.Error() + "."}
	}
	if err != nil {
		return protocol.Event{Type: protocol.EvtError, Error: "Couldn't remove it: " + err.Error() + "."}
	}
	if forgetPush != nil {
		forgetPush(tokens)
	}
	if client != nil {
		// Not connected: the list goes with the next connection, before
		// anything else.
		_ = client.SendRemoved(all)
	}
	return protocol.Event{Type: protocol.EvtDevices, Devices: devices.List()}
}
