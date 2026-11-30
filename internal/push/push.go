// Package push delivers alerts to a phone that is not currently connected.
//
// The daemon posts straight to Expo's push service rather than routing through
// the relay. That keeps the relay's zero-storage promise intact — it never sees
// a notification — and means a self-hosted relay needs no push configuration at
// all.
//
// What travels off the machine is deliberately thin. A local notification is
// composed on the phone from data it already holds, but a push payload passes
// through Expo and Apple, so by default it carries a session name and a reason
// and no transcript content. IncludePreview opts into sending a short excerpt
// for anyone who would rather read the answer on the lock screen.
package push

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// ExpoEndpoint is Expo's push service.
const ExpoEndpoint = "https://exp.host/--/api/v2/push/send"

const (
	// maxTokens bounds the store. A phone that reinstalls produces a new token,
	// and the old one lingers until Expo reports it unregistered.
	maxTokens = 32
	// tokenTTL retires a device that has not checked in. Expo tokens are stable,
	// so this only sheds phones that stopped using the daemon entirely.
	tokenTTL = 60 * 24 * time.Hour
	// sendTimeout bounds one delivery. Alerts are worth little late, and the
	// caller is a discovery sweep that must not stall behind a slow network.
	sendTimeout = 10 * time.Second
	// maxPreviewRunes caps an opted-in excerpt. Lock screens truncate anyway.
	maxPreviewRunes = 140
)

// Config controls what leaves the machine.
type Config struct {
	// IncludePreview attaches a short excerpt of the agent's output. Off by
	// default: that text passes through Expo and Apple, which is a different
	// trust boundary from a notification composed on the phone.
	IncludePreview bool `json:"includePreview,omitempty"`
}

// Token is one registered device.
type Token struct {
	SourceID string `json:"sourceId,omitempty"`
	Value    string `json:"value"`
	// LastSeen is refreshed whenever the app re-registers, which it does on
	// every connect, so an active phone never expires.
	LastSeen int64 `json:"lastSeen"`
	// MuteFinished and MuteNeedsYou record the alerts this phone turned off.
	// Stored as mutes rather than wishes so a file written before the choice
	// existed reads as "everything on", which is what those phones received.
	MuteFinished bool `json:"muteFinished,omitempty"`
	MuteNeedsYou bool `json:"muteNeedsYou,omitempty"`
	// MuteAgentman is a mute for the same reason. Agents is a wish instead:
	// each agent's own alerts while Agentman is on are only for phones that
	// asked for them.
	MuteAgentman bool `json:"muteAgentman,omitempty"`
	Agents       bool `json:"agents,omitempty"`
	// Owner is the device token of the phone that registered this one, as
	// the relay names it ("t" and 16 hex digits), so removing that phone
	// stops its notifications too. Empty for one registered before owners
	// were kept.
	Owner string `json:"owner,omitempty"`
}

// Kind is what an alert is about, which is what a phone chooses by.
type Kind string

const (
	// KindFinished: an agent finished its turn.
	KindFinished Kind = "finished"
	// KindNeedsYou: an agent is blocked on an approval or a question.
	KindNeedsYou Kind = "needs_you"
	// KindAgentman: Agentman has something to say, such as a reply, a brief
	// or word from an agent.
	KindAgentman Kind = "agentman"
	// KindSecurity: something about who can reach this Mac, such as a
	// device that has just paired. Every phone takes it, whatever it chose.
	KindSecurity Kind = "security"
)

// Prefs is one phone's choice of alerts.
type Prefs struct {
	SourceID string
	Finished bool
	NeedsYou bool
	Agentman bool
	// Agents takes each agent's own alerts even while Agentman is on and
	// speaks for them. Off unless asked for.
	Agents bool
}

// DefaultPrefs is what a phone gets until it chooses: everything but each
// agent's own alerts while Agentman speaks for them.
var DefaultPrefs = Prefs{Finished: true, NeedsYou: true, Agentman: true}

// wants reports whether a phone with these preferences takes this kind.
func (p Prefs) wants(kind Kind) bool {
	switch kind {
	case KindFinished:
		return p.Finished
	case KindNeedsYou:
		return p.NeedsYou
	case KindAgentman:
		return p.Agentman
	}
	return true
}

// The app's own alert sounds. They ship inside the app (mobile/assets/sounds,
// bundled by the expo-notifications plugin), which is what lets iOS play them
// for a push that arrives while the app is closed. A phone on a build without
// them gets the default sound instead, so the daemon and the app can update in
// either order.
const (
	SoundNeedsYou = "agentman-needs-you.wav"
	SoundFinished = "agentman-finished.wav"
)

// sound is the file a push of this kind asks the phone to play.
func (k Kind) sound() string {
	switch k {
	case KindFinished, KindAgentman:
		return SoundFinished
	case KindNeedsYou:
		return SoundNeedsYou
	}
	return "default"
}

type device struct {
	lastSeen int64
	prefs    Prefs
	owner    string
}

// Store holds registered device tokens, persisted beside the daemon's config.
type Store struct {
	path string

	mu     sync.Mutex
	tokens map[string]device
}

// NewStore loads the token file, tolerating a missing or unreadable one: push
// is an enhancement, and failing to read it must never stop the daemon.
func NewStore(dir string) *Store {
	s := &Store{
		path:   filepath.Join(dir, "push.json"),
		tokens: map[string]device{},
	}
	raw, err := os.ReadFile(s.path)
	if err != nil {
		return s
	}
	var stored []Token
	if json.Unmarshal(raw, &stored) != nil {
		return s
	}
	cutoff := time.Now().Add(-tokenTTL).UnixMilli()
	for _, token := range stored {
		if ValidToken(token.Value) && token.LastSeen > cutoff {
			s.tokens[token.Value] = device{
				lastSeen: token.LastSeen, owner: token.Owner,
				prefs: Prefs{
					SourceID: token.SourceID, Finished: !token.MuteFinished, NeedsYou: !token.MuteNeedsYou,
					Agentman: !token.MuteAgentman, Agents: token.Agents,
				},
			}
		}
	}
	return s
}

// ValidToken reports whether a string is shaped like an Expo push token.
//
// Checked because the value is supplied by whoever holds a device credential
// and is then sent to a third-party API. A malformed token cannot be delivered
// to, and an unbounded one has no business being persisted.
func ValidToken(value string) bool {
	if len(value) < 20 || len(value) > 256 {
		return false
	}
	if !strings.HasPrefix(value, "ExponentPushToken[") &&
		!strings.HasPrefix(value, "ExpoPushToken[") {
		return false
	}
	return strings.HasSuffix(value, "]")
}

// Register records a device, refreshing it if already known, with its choice
// of alerts. A nil choice keeps the one already recorded, or gives a phone
// seen for the first time the defaults: that is an app from before the
// choice existed. Returns whether the device is new.
func (s *Store) Register(value string, prefs *Prefs) (bool, error) {
	return s.RegisterFor(value, prefs, "")
}

// RegisterFor is Register for the phone whose device token is owner, kept so
// removing that phone stops its notifications. An empty owner keeps the one
// already recorded.
func (s *Store) RegisterFor(value string, prefs *Prefs, owner string) (bool, error) {
	if !ValidToken(value) {
		return false, fmt.Errorf("push: not an Expo push token")
	}
	s.mu.Lock()
	previous, existed := s.tokens[value]
	next := device{lastSeen: time.Now().UnixMilli(), prefs: DefaultPrefs, owner: owner}
	if existed {
		next.prefs = previous.prefs
		if owner == "" {
			next.owner = previous.owner
		}
	}
	if prefs != nil {
		next.prefs = *prefs
	}
	s.tokens[value] = next
	if len(s.tokens) > maxTokens {
		s.evictOldestLocked()
	}
	s.mu.Unlock()
	if err := s.save(); err != nil {
		return !existed, err
	}
	return !existed, nil
}

// ForgetOwners drops the push registrations of removed phones: those whose
// owner is one of owners, and those registered before owners were kept,
// which can't be told apart from a removed phone's. A phone still paired
// registers again the next time it connects, owned this time.
func (s *Store) ForgetOwners(owners []string) int {
	gone := map[string]bool{}
	for _, owner := range owners {
		gone[owner] = true
	}
	s.mu.Lock()
	dropped := 0
	for token, device := range s.tokens {
		if device.owner == "" || gone[device.owner] {
			delete(s.tokens, token)
			dropped++
		}
	}
	s.mu.Unlock()
	if dropped > 0 {
		_ = s.save()
	}
	return dropped
}

// Clear drops every registration: after the Mac's pairings are all reset,
// no phone should hear from it until it pairs again.
func (s *Store) Clear() {
	s.mu.Lock()
	s.tokens = map[string]device{}
	s.mu.Unlock()
	_ = s.save()
}

// Forget drops a token Expo has told us is dead.
func (s *Store) Forget(value string) {
	s.mu.Lock()
	delete(s.tokens, value)
	s.mu.Unlock()
	_ = s.save()
}

// Tokens returns the currently registered devices.
func (s *Store) Tokens() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]string, 0, len(s.tokens))
	for token := range s.tokens {
		out = append(out, token)
	}
	return out
}

// TokensFor returns the devices that want this kind of alert.
func (s *Store) TokensFor(kind Kind) []string {
	return s.tokensFor(Alert{Kind: kind})
}

// tokensFor returns the devices that take this alert: those that want its
// kind and, for an agent's own alert that Agentman covers, those that asked
// for every agent too.
func (s *Store) tokensFor(alert Alert) []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]string, 0, len(s.tokens))
	for token, device := range s.tokens {
		if alert.Kind != "" && !device.prefs.wants(alert.Kind) {
			continue
		}
		if alert.Covered && !device.prefs.Agents {
			continue
		}
		out = append(out, token)
	}
	return out
}

func (s *Store) evictOldestLocked() {
	oldest, oldestAt := "", int64(0)
	for token, device := range s.tokens {
		if oldest == "" || device.lastSeen < oldestAt {
			oldest, oldestAt = token, device.lastSeen
		}
	}
	delete(s.tokens, oldest)
}

func (s *Store) save() error {
	s.mu.Lock()
	stored := make([]Token, 0, len(s.tokens))
	for token, device := range s.tokens {
		stored = append(stored, Token{
			SourceID: device.prefs.SourceID, Value: token,
			LastSeen:     device.lastSeen,
			MuteFinished: !device.prefs.Finished,
			MuteNeedsYou: !device.prefs.NeedsYou,
			MuteAgentman: !device.prefs.Agentman,
			Agents:       device.prefs.Agents,
			Owner:        device.owner,
		})
	}
	s.mu.Unlock()
	body, err := json.MarshalIndent(stored, "", "  ")
	if err != nil {
		return err
	}
	return writeFileAtomic(s.path, body, 0o600)
}

// Alert is one notification to deliver.
type Alert struct {
	// Kind decides which phones receive it. Empty reaches every phone.
	Kind  Kind
	Title string
	Body  string
	// SessionID lets the app open the right screen when the alert is tapped.
	SessionID string
	// Agentman marks an alert from Agentman, which opens its conversation
	// rather than the agent's.
	Agentman bool
	// Covered marks an agent's own alert while Agentman is on and speaks
	// for the agents, for an agent the user hasn't asked to hear from
	// itself. Only phones that asked for every agent too take it.
	Covered bool
}

// Sender posts alerts to Expo.
type Sender struct {
	Endpoint string
	Client   *http.Client
	Store    *Store
	Config   Config
}

// NewSender builds a sender with a bounded HTTP client.
func NewSender(store *Store, cfg Config) *Sender {
	return &Sender{
		Endpoint: ExpoEndpoint,
		Client:   &http.Client{Timeout: sendTimeout},
		Store:    store,
		Config:   cfg,
	}
}

type expoMessage struct {
	To    string         `json:"to"`
	Title string         `json:"title"`
	Body  string         `json:"body"`
	Sound string         `json:"sound"`
	Data  map[string]any `json:"data,omitempty"`
}

type expoResponse struct {
	Data []struct {
		Status  string `json:"status"`
		Message string `json:"message"`
		Details struct {
			Error string `json:"error"`
		} `json:"details"`
	} `json:"data"`
}

// Send delivers one alert to every registered device that wants its kind.
//
// Errors are returned for logging but are never fatal: a failed push is a
// missed convenience, and the app still shows the state when next opened.
func (s *Sender) Send(ctx context.Context, alert Alert) error {
	if s == nil || s.Store == nil {
		return nil
	}
	tokens := s.Store.tokensFor(alert)
	if len(tokens) == 0 {
		return nil
	}

	messages := make([]expoMessage, 0, len(tokens))
	for _, token := range tokens {
		message := expoMessage{
			To: token, Title: alert.Title, Body: alert.Body, Sound: alert.Kind.sound(),
		}
		if alert.SessionID != "" || alert.Agentman {
			message.Data = map[string]any{}
			s.Store.mu.Lock()
			sourceID := s.Store.tokens[token].prefs.SourceID
			s.Store.mu.Unlock()
			if sourceID != "" {
				message.Data["deviceId"] = sourceID
			}
			if alert.SessionID != "" {
				message.Data["sessionId"] = alert.SessionID
			}
			if alert.Agentman {
				message.Data["agentman"] = true
			}
		}
		messages = append(messages, message)
	}

	body, err := json.Marshal(messages)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, sendTimeout)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.Endpoint, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", "application/json")

	resp, err := s.Client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("push: expo returned %s", resp.Status)
	}

	var decoded expoResponse
	if err := json.NewDecoder(resp.Body).Decode(&decoded); err != nil {
		return err
	}
	// Expo answers per message, in the order sent. A device that has uninstalled
	// the app reports DeviceNotRegistered, which is the only reliable signal that
	// a token is dead — dropping it keeps the store from growing forever.
	var failures []error
	for i, result := range decoded.Data {
		if result.Status == "ok" || i >= len(tokens) {
			continue
		}
		if result.Details.Error == "DeviceNotRegistered" {
			s.Store.Forget(tokens[i])
			continue
		}
		failures = append(failures, errors.New(result.Message))
	}
	return errors.Join(failures...)
}

// Preview returns the excerpt to attach to an alert, honouring the config.
func (s *Sender) Preview(text string) string {
	if s == nil || !s.Config.IncludePreview {
		return ""
	}
	return clip(text, maxPreviewRunes)
}

func clip(text string, limit int) string {
	text = strings.Join(strings.Fields(text), " ")
	runes := []rune(text)
	if len(runes) <= limit {
		return text
	}
	return strings.TrimSpace(string(runes[:limit])) + "…"
}

// writeFileAtomic mirrors the hook package: a crash mid-write must not leave a
// truncated token file behind.
func writeFileAtomic(path string, data []byte, perm os.FileMode) error {
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, filepath.Base(path)+".tmp-*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)

	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Chmod(perm); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Sync(); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmpName, path)
}
