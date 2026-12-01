package main

import (
	"context"
	"time"

	"github.com/lenajeremy/agentman/internal/daemon"
	"github.com/lenajeremy/agentman/internal/protocol"
)

// prefsRequests answers what is asked of the user's prefs for projects and
// agents: reading them, changing one, a project's picture. Phones may do
// all of it, as the Mac app may; only the Mac app brings its own prefs over
// (macApp), as only it had any.
func prefsRequests(next handler, prefs *daemon.PrefsStore, macApp bool) handler {
	return func(ctx context.Context, from string, req protocol.Request) protocol.Event {
		switch req.Type {
		case protocol.ReqPrefs:
			current := prefs.Prefs()
			return protocol.Event{Type: protocol.EvtPrefs, Prefs: &current}
		case protocol.ReqChangePrefs:
			if req.Change == nil {
				return protocol.Event{Type: protocol.EvtError, Error: "Say what to change."}
			}
			changed, err := prefs.Change(*req.Change, time.Now())
			if err != nil {
				return protocol.Event{Type: protocol.EvtError, Error: sentenceOf(err)}
			}
			return protocol.Event{Type: protocol.EvtPrefs, Prefs: &changed}
		case protocol.ReqProjectPicture:
			if req.Change == nil || req.Change.Project == "" {
				return protocol.Event{Type: protocol.EvtError, Error: "Say which project's picture."}
			}
			picture, err := prefs.Picture(req.Change.Project)
			if err != nil {
				return protocol.Event{Type: protocol.EvtError, Error: sentenceOf(err)}
			}
			return protocol.Event{Type: protocol.EvtProjectPicture, ProjectPicture: &picture}
		case protocol.ReqSeedPrefs:
			if !macApp || req.Seed == nil {
				break
			}
			seeded, err := prefs.Seed(*req.Seed)
			if err != nil {
				return protocol.Event{Type: protocol.EvtError, Error: sentenceOf(err)}
			}
			return protocol.Event{Type: protocol.EvtPrefs, Prefs: &seeded}
		}
		return next(ctx, from, req)
	}
}

// sentenceOf is an error as a sentence: a capital, a full stop.
func sentenceOf(err error) string {
	text := err.Error()
	if text == "" {
		return text
	}
	if text[0] >= 'a' && text[0] <= 'z' {
		text = string(text[0]-'a'+'A') + text[1:]
	}
	if text[len(text)-1] != '.' {
		text += "."
	}
	return text
}
