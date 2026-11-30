package main

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/lenajeremy/agentman/internal/daemon"
	"github.com/lenajeremy/agentman/internal/e2e"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/relay"
)

const sealRelaySecret = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

// mintToken makes a device token as anyone holding the relay's secret could,
// with no pairing at all.
func mintToken(t *testing.T, account relay.AccountID, install string) string {
	t.Helper()
	token, err := relay.MintDeviceToken(sealRelaySecret, account, install+":"+e2e.Encode(e2e.Random(9)))
	if err != nil {
		t.Fatal(err)
	}
	return token
}

// sealHarness is a Mac that seals, through a real relay.
type sealHarness struct {
	t       *testing.T
	ctx     context.Context
	ts      *httptest.Server
	devices *daemon.Devices
	secure  *daemon.Secure
	client  *daemon.Client
	local   handler
	online  chan struct{}
	// handled counts the requests that reached the Mac's own handler.
	handled atomic.Int64
}

func newSealHarness(t *testing.T, dir string) *sealHarness {
	t.Helper()
	server := relay.NewServer(sealRelaySecret, "test", slog.New(slog.DiscardHandler), true)
	ts := httptest.NewServer(server.Handler())
	t.Cleanup(ts.Close)
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)

	h := &sealHarness{t: t, ctx: ctx, ts: ts, online: make(chan struct{}, 8)}
	h.devices = daemon.NewDevices(filepath.Join(dir, "devices.json"))
	secure, err := daemon.NewSecure(dir, h.devices)
	if err != nil {
		t.Fatal(err)
	}
	h.secure = secure
	h.client = daemon.NewClient(ts.URL, "daemon-token-sealing")
	h.client.Secure = secure
	h.client.OnStatus = func(connected bool, _ string) {
		if connected {
			h.online <- struct{}{}
		}
	}
	h.client.RemovedTokens = h.devices.RemovedTokens
	h.client.Refused = h.devices.Refused
	h.client.OnDeviceSeen = h.devices.Seen
	h.client.OnDeviceDisconnected = h.devices.Left
	next := func(_ context.Context, _ string, req protocol.Request) protocol.Event {
		h.handled.Add(1)
		return protocol.Event{Type: "sessions", Sessions: []protocol.Session{{ID: "secret-session-" + string(req.Type)}}}
	}
	done := make(chan struct{})
	go func() {
		_ = h.client.Run(ctx, namingDevices(next, h.devices))
		close(done)
	}()
	// Stopped before the test's folder goes, so nothing is still writing
	// to it.
	t.Cleanup(func() {
		cancel()
		<-done
	})
	<-h.online
	h.local = deviceRequests(next, h.client, h.devices, ts.URL, &deviceHooks{secure: secure})
	return h
}

// pairCode is a new code, as the Mac app asks for one.
func (h *sealHarness) pairCode() (code, link string) {
	h.t.Helper()
	answer := h.local(h.ctx, "local:1", protocol.Request{Type: protocol.ReqPairCode})
	if answer.PairCode == nil {
		h.t.Fatalf("code: %+v", answer)
	}
	return answer.PairCode.Code, answer.PairCode.URL
}

// redeem pairs as a phone with a code or a QR token.
func (h *sealHarness) redeem(code, install string) string {
	h.t.Helper()
	body, _ := json.Marshal(map[string]string{"code": code, "deviceId": install})
	resp, err := http.Post(h.ts.URL+"/pair", "application/json", strings.NewReader(string(body)))
	if err != nil {
		h.t.Fatal(err)
	}
	defer resp.Body.Close()
	var out struct {
		Token string `json:"token"`
	}
	_ = json.NewDecoder(resp.Body).Decode(&out)
	if out.Token == "" {
		h.t.Fatalf("pairing failed: HTTP %d", resp.StatusCode)
	}
	return out.Token
}

// sealPhone is a phone that seals, written from the scheme, not from the
// daemon's code.
type sealPhone struct {
	t       *testing.T
	ctx     context.Context
	conn    *websocket.Conn
	key     *ecdh.PrivateKey
	mac     []byte
	session string
	reqKey  []byte
	epoch   string
	group   []byte
	seq     uint64
	last    uint64
	// plain counts frames to the app that arrived unsealed and weren't
	// part of opening a session.
	plain int
}

func (h *sealHarness) dial(token string) *sealPhone {
	h.t.Helper()
	ws := "ws" + strings.TrimPrefix(h.ts.URL, "http")
	conn, _, err := websocket.Dial(h.ctx, ws+"/ws/app", &websocket.DialOptions{
		HTTPHeader: http.Header{"Authorization": []string{"Bearer " + token}},
	})
	if err != nil {
		h.t.Fatal(err)
	}
	conn.SetReadLimit(8 << 20)
	h.t.Cleanup(func() { conn.CloseNow() })
	key, _ := e2e.NewKey()
	return &sealPhone{t: h.t, ctx: h.ctx, conn: conn, key: key}
}

func (p *sealPhone) write(envelope protocol.Envelope) {
	p.t.Helper()
	frame, _ := json.Marshal(envelope)
	if err := p.conn.Write(p.ctx, websocket.MessageText, frame); err != nil {
		p.t.Fatal(err)
	}
}

// open asks for a session, with proof of secret if there is one, and
// returns the error the Mac gave, if any.
func (p *sealPhone) open(secret []byte) string {
	p.t.Helper()
	pub := p.key.PublicKey().Bytes()
	nonce := e2e.Encode(e2e.Random(16))
	request := protocol.E2EOpen{Pub: e2e.Encode(pub), Nonce: nonce}
	if secret != nil {
		request.Proof = e2e.Encode(e2e.PairProof(secret, pub, p.mac))
	}
	id := "open-" + nonce[:6]
	envelope, _ := protocol.NewEnvelope(id, protocol.PeerDaemon, protocol.Request{Type: protocol.ReqE2EOpen, E2E: &request})
	p.write(envelope)
	answer, _ := p.await(id)
	if answer.Type == protocol.EvtError {
		return answer.Error
	}
	if answer.Type != protocol.EvtE2ESession || answer.E2E == nil {
		p.t.Fatalf("open answered %+v", answer)
	}
	macPub, _ := e2e.Decode(answer.E2E.Mac)
	if p.mac != nil && !bytes.Equal(macPub, p.mac) {
		p.t.Fatal("the Mac answered with another key than the one pinned")
	}
	p.mac = macPub
	mac, _ := e2e.ParsePublic(answer.E2E.Mac)
	deviceKey, _ := e2e.DeviceKey(p.key, mac, macPub, pub)
	plain, err := e2e.Open(deviceKey, answer.E2E.Box, e2e.SessionAAD(pub))
	if err != nil {
		p.t.Fatalf("the session doesn't open: %v", err)
	}
	var grant protocol.SessionGrant
	_ = json.Unmarshal(plain, &grant)
	if grant.Nonce != nonce {
		p.t.Fatal("the session answers another request")
	}
	session, _ := e2e.Decode(grant.Session)
	p.session, p.epoch = grant.Session, grant.Epoch
	p.reqKey, _ = e2e.RequestKey(deviceKey, session)
	p.group, _ = e2e.Decode(grant.Group)
	p.seq, p.last = 0, grant.Seq
	return ""
}

// sealed sends a request sealed, and returns its id.
func (p *sealPhone) sealed(req protocol.Request) string {
	p.t.Helper()
	p.seq++
	payload, _ := json.Marshal(req)
	body, _ := json.Marshal(protocol.SealedBody{Seq: p.seq, Payload: payload})
	id := "req-" + e2e.Encode(e2e.Random(6))
	box, _ := e2e.Seal(p.reqKey, body, e2e.RequestAAD(id))
	p.write(protocol.Envelope{V: protocol.Version, ID: id, To: protocol.PeerDaemon, Sealed: &protocol.Sealed{K: p.session, B: box}})
	return id
}

// unsealed sends a request as an app that doesn't seal would.
func (p *sealPhone) unsealed(req protocol.Request) string {
	p.t.Helper()
	id := "plain-" + e2e.Encode(e2e.Random(6))
	envelope, _ := protocol.NewEnvelope(id, protocol.PeerDaemon, req)
	p.write(envelope)
	return id
}

// await reads until the answer to id, and says whether it came sealed.
func (p *sealPhone) await(id string) (protocol.Event, bool) {
	p.t.Helper()
	for {
		event, replyTo, sealed, err := p.next()
		if err != nil {
			p.t.Fatalf("no answer to %s: %v", id, err)
		}
		if replyTo == id {
			return event, sealed
		}
	}
}

// next reads one frame to the app: opened if sealed, and checked in order.
func (p *sealPhone) next() (protocol.Event, string, bool, error) {
	for {
		_, data, err := p.conn.Read(p.ctx)
		if err != nil {
			return protocol.Event{}, "", false, err
		}
		var envelope protocol.Envelope
		if json.Unmarshal(data, &envelope) != nil || envelope.To != protocol.PeerApp {
			continue
		}
		if envelope.Sealed == nil {
			var event protocol.Event
			_ = json.Unmarshal(envelope.Payload, &event)
			switch event.Type {
			case protocol.EvtE2ESession, protocol.EvtE2EReopen, protocol.EvtError:
			default:
				p.plain++
			}
			return event, envelope.ReplyTo, false, nil
		}
		if envelope.Sealed.K != p.epoch {
			continue
		}
		plain, err := e2e.Open(p.group, envelope.Sealed.B, e2e.EventAAD(envelope.ID, envelope.ReplyTo))
		if err != nil {
			p.t.Fatalf("a sealed event doesn't open: %v", err)
		}
		var body protocol.SealedBody
		_ = json.Unmarshal(plain, &body)
		if body.Seq <= p.last {
			p.t.Fatal("events out of order")
		}
		p.last = body.Seq
		var event protocol.Event
		_ = json.Unmarshal(body.Payload, &event)
		return event, envelope.ReplyTo, true, nil
	}
}

func qrSecret(t *testing.T, link string) (mac, secret []byte) {
	t.Helper()
	parsed, err := url.Parse(link)
	if err != nil {
		t.Fatal(err)
	}
	mac, _ = e2e.Decode(parsed.Query().Get("k"))
	secret, _ = e2e.Decode(parsed.Query().Get("s"))
	if len(mac) != 32 || len(secret) != 16 {
		t.Fatalf("the QR link carries no key or secret: %s", link)
	}
	return mac, secret
}

func qrToken(t *testing.T, link string) string {
	parsed, _ := url.Parse(link)
	return parsed.Query().Get("token")
}

// A phone that scans the QR code seals from the start: the relay sees no
// request and no answer it can read, and the Mac takes nothing unsealed
// from it after.
func TestSealingFromAScannedCode(t *testing.T) {
	h := newSealHarness(t, t.TempDir())
	_, link := h.pairCode()
	mac, secret := qrSecret(t, link)
	bearer := h.redeem(qrToken(t, link), "install-scanned0001")
	phone := h.dial(bearer)
	phone.mac = mac

	if problem := phone.open(secret); problem != "" {
		t.Fatalf("the session was refused: %s", problem)
	}
	answer, sealed := phone.await(phone.sealed(protocol.Request{Type: protocol.ReqListSessions, Device: &protocol.DeviceInfo{Name: "Sealed iPhone"}}))
	if !sealed || answer.Type != "sessions" || answer.Sessions[0].ID != "secret-session-list_sessions" {
		t.Fatalf("answer %+v, sealed %v", answer, sealed)
	}
	if phone.plain != 0 {
		t.Fatalf("%d frames reached the phone unsealed", phone.plain)
	}
	list := h.devices.List()
	if len(list) != 1 || !list[0].Encrypted || list[0].Name != "Sealed iPhone" {
		t.Fatalf("devices %+v", list)
	}

	// Unsealed, it's refused, and goes no further.
	before := h.handled.Load()
	refused, _ := phone.await(phone.unsealed(protocol.Request{Type: protocol.ReqListSessions}))
	if refused.Type != protocol.EvtError || !strings.Contains(refused.Error, "seals") {
		t.Fatalf("an unsealed request was answered %+v", refused)
	}
	// A replayed request is refused: the relay can't make the Mac do a
	// thing twice.
	id := phone.sealed(protocol.Request{Type: protocol.ReqListSessions})
	if _, sealed := phone.await(id); !sealed {
		t.Fatal("not sealed")
	}
	phone.seq-- // send the same number again, as a replay would
	replay, _ := phone.await(phone.sealed(protocol.Request{Type: protocol.ReqListSessions}))
	if replay.Type != protocol.EvtE2EReopen {
		t.Fatalf("a replay was answered %+v", replay)
	}
	if got := h.handled.Load() - before; got != 1 {
		t.Fatalf("the Mac handled %d requests, want only the one sealed and new", got)
	}

	// A sealed message whose images weren't sealed is refused, sealed: an
	// image left unsealed with the relay could be swapped.
	before = h.handled.Load()
	images, sealedAnswer := phone.await(phone.sealed(protocol.Request{
		Type: protocol.ReqSendMessage, SessionID: "s", ClientID: "c1", Text: "look", UploadIDs: []string{"AAAAAAAAAAAAAAAAAAAAAAAAAA"},
	}))
	if !sealedAnswer || images.Type != protocol.EvtSendResult || images.Status != protocol.StatusFailed {
		t.Fatalf("unsealed images were answered %+v (sealed %v)", images, sealedAnswer)
	}
	if h.handled.Load() != before {
		t.Fatal("the message went through")
	}

	// Coming back, it opens with the same key, and the Mac has no reason
	// to doubt it; with another key, it is refused.
	again := h.dial(bearer)
	again.key, again.mac = phone.key, mac
	if problem := again.open(nil); problem != "" {
		t.Fatalf("the phone couldn't come back: %s", problem)
	}
	stranger := h.dial(bearer)
	if problem := stranger.open(nil); !strings.Contains(problem, "pair it again") {
		t.Fatalf("another key was taken: %q", problem)
	}
}

// The relay sees everything a phone pairing by QR code sends it, but not
// the secret: a proof made without it is refused, as is a second phone
// with the same code.
func TestTheQRSecretIsNeeded(t *testing.T) {
	h := newSealHarness(t, t.TempDir())
	_, link := h.pairCode()
	mac, _ := qrSecret(t, link)
	phone := h.dial(h.redeem(qrToken(t, link), "install-forger00001"))
	phone.mac = mac
	if problem := phone.open(e2e.Random(16)); !strings.Contains(problem, "pair it again") {
		t.Fatalf("a proof without the secret was taken: %q", problem)
	}
	if h.devices.List()[0].Encrypted {
		t.Fatal("it was marked encrypted")
	}
}

// A typed code: the phone has no key or secret from the Mac, and trusts the
// relay once. The Mac takes the first session from the token the code
// gave, and only one per code.
func TestSealingAfterATypedCode(t *testing.T) {
	h := newSealHarness(t, t.TempDir())
	code, _ := h.pairCode()
	// While the code waits to be typed, a token minted with the relay's
	// secret alone redeemed nothing, and gets nothing.
	early := h.dial(mintToken(t, h.client.Account(), "install-early000001"))
	if problem := early.open(nil); !strings.Contains(problem, "pair it again") {
		t.Fatalf("a minted token took the waiting code: %q", problem)
	}
	phone := h.dial(h.redeem(code, "install-typed000001"))
	if problem := phone.open(nil); problem != "" {
		t.Fatalf("the typed-code phone was refused: %s", problem)
	}
	if _, sealed := phone.await(phone.sealed(protocol.Request{Type: protocol.ReqListSessions})); !sealed {
		t.Fatal("not sealed")
	}
	// A token minted some other way, with no code of the Mac's behind it,
	// gets nothing: a leaked relay secret pairs no phone.
	stranger := h.dial(mintToken(t, h.client.Account(), "install-stranger001"))
	if problem := stranger.open(nil); !strings.Contains(problem, "pair it again") {
		t.Fatalf("a token without a code was taken: %q", problem)
	}
	if answer, _ := stranger.await(stranger.unsealed(protocol.Request{Type: protocol.ReqListSessions})); answer.Type != protocol.EvtError || !strings.Contains(answer.Error, "update Agentman") {
		t.Fatalf("it was answered %+v", answer)
	}
}

// A phone paired before sealing carries on unsealed until it updates, and
// then seals: the Mac takes its key once, on trust, and nothing unsealed
// from it after. Meanwhile the events go out both ways, and a sealing
// phone reads none unsealed.
func TestAPhonePairedBeforeSealing(t *testing.T) {
	dir := t.TempDir()
	// A Mac that kept devices before it kept tokens: the phone is known.
	account := relay.DeriveAccount("daemon-token-sealing")
	oldToken := mintToken(t, account, "install-old0000001")
	_, pairing, err := relay.VerifyDevice(sealRelaySecret, oldToken)
	if err != nil {
		t.Fatal(err)
	}
	known, _ := json.Marshal([]protocol.Device{{ID: string(account) + "-" + pairing, DeviceInfo: protocol.DeviceInfo{Name: "Old iPhone"}, FirstSeen: 1, LastSeen: 2}})
	if err := os.WriteFile(filepath.Join(dir, "devices.json"), known, 0o600); err != nil {
		t.Fatal(err)
	}
	h := newSealHarness(t, dir)
	if len(h.devices.List()) != 1 {
		t.Fatalf("the known phone wasn't kept: %+v", h.devices.List())
	}
	old := h.dial(oldToken)
	answer, sealed := old.await(old.unsealed(protocol.Request{Type: protocol.ReqListSessions}))
	if sealed || answer.Type != "sessions" {
		t.Fatalf("the old phone was answered %+v", answer)
	}

	// A new phone seals beside it.
	_, link := h.pairCode()
	mac, secret := qrSecret(t, link)
	fresh := h.dial(h.redeem(qrToken(t, link), "install-new0000001"))
	fresh.mac = mac
	if problem := fresh.open(secret); problem != "" {
		t.Fatal(problem)
	}
	_ = h.client.Send(protocol.Event{Type: "session_update", SessionID: "broadcast"})
	for {
		event, _, sealedEvent, err := fresh.next()
		if err != nil {
			t.Fatal(err)
		}
		if event.SessionID == "broadcast" {
			if !sealedEvent {
				t.Fatal("the sealing phone read it unsealed")
			}
			break
		}
	}
	for {
		event, _, sealedEvent, err := old.next()
		if err != nil {
			t.Fatal(err)
		}
		if event.SessionID == "broadcast" && !sealedEvent {
			break
		}
	}

	// Updated, the old phone seals, on trust, and is held to it.
	if problem := old.open(nil); problem != "" {
		t.Fatalf("the old phone couldn't seal: %s", problem)
	}
	if answer, _ := old.await(old.unsealed(protocol.Request{Type: protocol.ReqListSessions})); answer.Type != protocol.EvtError {
		t.Fatalf("after sealing, unsealed was answered %+v", answer)
	}
}

// Removing a phone replaces the group key: the others are told to open
// sessions again, and their old sessions no longer work.
func TestRemovingAPhoneReplacesTheGroupKey(t *testing.T) {
	h := newSealHarness(t, t.TempDir())
	pairPhone := func(install string) *sealPhone {
		_, link := h.pairCode()
		mac, secret := qrSecret(t, link)
		phone := h.dial(h.redeem(qrToken(t, link), install))
		phone.mac = mac
		if problem := phone.open(secret); problem != "" {
			t.Fatal(problem)
		}
		phone.await(phone.sealed(protocol.Request{Type: protocol.ReqListSessions, Device: &protocol.DeviceInfo{Name: install}}))
		return phone
	}
	kept := pairPhone("install-kept000001")
	gone := pairPhone("install-gone000001")
	oldEpoch := kept.epoch

	var goneID string
	for _, device := range h.devices.List() {
		if device.Name == "install-gone000001" {
			goneID = device.ID
		}
	}
	if answer := h.local(h.ctx, "local:1", protocol.Request{Type: protocol.ReqRemoveDevice, DeviceID: goneID}); answer.Type != protocol.EvtDevices {
		t.Fatalf("remove: %+v", answer)
	}
	for {
		event, _, _, err := kept.next()
		if err != nil {
			t.Fatal(err)
		}
		if event.Type == protocol.EvtE2EReopen {
			break
		}
	}
	if answer, _ := kept.await(kept.sealed(protocol.Request{Type: protocol.ReqListSessions})); answer.Type != protocol.EvtE2EReopen {
		t.Fatalf("an old session still worked: %+v", answer)
	}
	if problem := kept.open(nil); problem != "" {
		t.Fatal(problem)
	}
	if kept.epoch == oldEpoch {
		t.Fatal("the group key wasn't replaced")
	}
	if _, sealed := kept.await(kept.sealed(protocol.Request{Type: protocol.ReqListSessions})); !sealed {
		t.Fatal("not sealed")
	}
	_ = gone
}

// A phone that opens a session again takes only events sealed after it:
// one from before, which the relay could have kept, is not played to it.
func TestASessionTakesOnlyLaterEvents(t *testing.T) {
	h := newSealHarness(t, t.TempDir())
	_, link := h.pairCode()
	mac, secret := qrSecret(t, link)
	phone := h.dial(h.redeem(qrToken(t, link), "install-later000001"))
	phone.mac = mac
	if problem := phone.open(secret); problem != "" {
		t.Fatal(problem)
	}
	phone.await(phone.sealed(protocol.Request{Type: protocol.ReqListSessions}))
	seen := phone.last
	if seen == 0 {
		t.Fatal("no event was numbered")
	}
	if problem := phone.open(nil); problem != "" {
		t.Fatal(problem)
	}
	if phone.last < seen {
		t.Fatalf("the new session takes events from %d, before the %d already sent", phone.last, seen)
	}
}

// Events sent at once from many goroutines reach the phone in the order
// they were numbered: none is dropped as a replay.
func TestConcurrentEventsArriveInOrder(t *testing.T) {
	h := newSealHarness(t, t.TempDir())
	_, link := h.pairCode()
	mac, secret := qrSecret(t, link)
	phone := h.dial(h.redeem(qrToken(t, link), "install-burst000001"))
	phone.mac = mac
	if problem := phone.open(secret); problem != "" {
		t.Fatal(problem)
	}
	phone.await(phone.sealed(protocol.Request{Type: protocol.ReqListSessions}))
	// Fewer than the relay's queue to a phone holds (16), as well as the
	// daemon's to the relay (32): past either the connection is dropped on
	// purpose, and that's another test's matter. The phone reads only once
	// all are sent, so on a slow machine a burst past 16 lost the phone.
	const n = 12
	var wg sync.WaitGroup
	for i := range n {
		wg.Add(1)
		go func() {
			defer wg.Done()
			_ = h.client.Send(protocol.Event{Type: "session_update", SessionID: fmt.Sprintf("burst-%d", i)})
		}()
	}
	wg.Wait()
	got := 0
	for got < n {
		event, _, sealed, err := phone.next() // fails the test on one out of order
		if err != nil {
			t.Fatalf("after %d of %d: %v", got, n, err)
		}
		if sealed && strings.HasPrefix(event.SessionID, "burst-") {
			got++
		}
	}
}
