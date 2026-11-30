package daemon

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math/rand/v2"
	"net/http"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/relay"
)

const (
	maxFrame     = 4 << 20
	writeTimeout = 10 * time.Second
	// A short ordered burst queue keeps refresh, hook, and history work from
	// blocking on a slow relay socket. If it fills, reconnect/history recovery
	// is safer than retaining an unbounded copy of live transcript data.
	relayOutboundQueue = 32
	relayOutboundBytes = 8 << 20
	relayPingInterval  = 30 * time.Second
	// Reconnect backoff. A laptop lid closes, a train enters a tunnel, the
	// relay redeploys — all routine, none worth surfacing as an error.
	minBackoff = time.Second
	maxBackoff = 30 * time.Second
	// A paired device is trusted to control the user's agents, but it must not
	// be able to exhaust the daemon with an unbounded number of simultaneous
	// history reads or process-control requests.
	maxConcurrentRequests = 32
)

// Client connects a daemon to a relay and keeps that connection alive.
type Client struct {
	url   string
	token string

	mu sync.Mutex
	ws *daemonRelayConn
	// pairing holds each pairing request still waiting for the relay's
	// answer, by the request's envelope id, which the answer quotes.
	pairing map[string]chan protocol.Control

	// OnPairCode is called when the relay issues a pairing code no request
	// is waiting for.
	OnPairCode func(code, token string, expiresAt time.Time)
	// OnDeviceSeen is called for each request a device sends through the
	// relay.
	OnDeviceSeen func(deviceID string)
	// OnStatus reports connection transitions for the CLI to display.
	OnStatus func(connected bool, detail string)
	// OnDeviceDisconnected releases subscriptions owned by one app socket:
	// the relay says it closed.
	OnDeviceDisconnected func(deviceID string)
	// OnDeviceUnreachable is the same for an app socket this daemon lost
	// sight of because its own connection to the relay ended. The phone's
	// may well be open still, and come back under the same name once this
	// daemon reconnects. Without it, OnDeviceDisconnected is called instead.
	OnDeviceUnreachable func(deviceID string)
	// RemovedTokens is the device tokens the user has removed, sent to the
	// relay first thing on each connection, before any event, so a removed
	// device that connected while this daemon was away hears nothing.
	RemovedTokens func() []string
	// Refused says whether a device's connection carries a removed token:
	// its requests are answered with an error and go no further.
	Refused func(deviceID string) bool
	// Secure seals what goes to phones and opens what comes from them;
	// without it nothing is sealed.
	Secure *Secure
	// sealMu keeps sealed events in the order they are numbered: a phone
	// takes none numbered lower than the last it took.
	sealMu sync.Mutex
}

// NewClient creates a relay client. The URL may use http(s) or ws(s).
func NewClient(relayURL, daemonToken string) *Client {
	return &Client{url: normalizeWS(relayURL), token: daemonToken}
}

// Drain waits, up to timeout, for what has been sent to leave for the
// relay: before the connection is closed on purpose, so a last word isn't
// lost with it.
func (c *Client) Drain(timeout time.Duration) {
	c.mu.Lock()
	conn := c.ws
	c.mu.Unlock()
	if conn == nil {
		return
	}
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		conn.queueMu.Lock()
		left := conn.queuedBytes
		conn.queueMu.Unlock()
		if left == 0 {
			// Taken off the queue is not yet written: a moment more for it.
			time.Sleep(50 * time.Millisecond)
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
}

// SetToken connects as another account from now on: the live connection
// closes, and Run reconnects with the new token.
func (c *Client) SetToken(token string) {
	c.mu.Lock()
	c.token = token
	conn := c.ws
	c.mu.Unlock()
	if conn != nil {
		_ = conn.Close()
	}
}

// Account returns the account this daemon's token maps to, which is what the
// relay derives independently. Useful for showing the user which account their
// devices will pair against.
func (c *Client) Account() relay.AccountID {
	c.mu.Lock()
	defer c.mu.Unlock()
	return relay.DeriveAccount(c.token)
}

// Send implements Transport, delivering a daemon event to connected apps.
//
// A missing connection is not an error: the daemon runs whether or not anyone
// is watching, and events for a disconnected relay are simply dropped rather
// than queued. Queuing would mean holding user data, which is what this design
// exists to avoid.
func (c *Client) Send(event protocol.Event) error {
	c.mu.Lock()
	conn := c.ws
	c.mu.Unlock()
	if conn == nil {
		return nil
	}

	return c.emit(conn, "", event, false)
}

// sendSealed numbers, seals and queues one event, all three in one go:
// two events numbered in one order and queued in the other would have the
// phone drop the first as a replay.
func (c *Client) sendSealed(conn *daemonRelayConn, replyTo string, payload json.RawMessage) error {
	c.sealMu.Lock()
	defer c.sealMu.Unlock()
	envelope := protocol.Envelope{V: protocol.Version, ID: newID(), ReplyTo: replyTo, To: protocol.PeerApp}
	sealed, err := c.Secure.SealEvent(envelope.ID, replyTo, payload)
	if err != nil {
		return err
	}
	envelope.Sealed = sealed
	frame, err := json.Marshal(envelope)
	if err != nil {
		return err
	}
	if len(frame) > conn.limit {
		return fmt.Errorf("daemon: event exceeds websocket frame limit")
	}
	return conn.Send(frame)
}

// SendUnsealed sends an event every phone can read, sealing or not: only
// for one that says nothing a phone may not, such as EvtE2EReopen.
func (c *Client) SendUnsealed(event protocol.Event) error {
	c.mu.Lock()
	conn := c.ws
	c.mu.Unlock()
	if conn == nil {
		return nil
	}
	return c.emit(conn, "", event, true)
}

// emit sends an event to the phones: sealed, to those with a session, and
// unsealed, to those connected that talk unsealed. Only an answer to
// e2e_open, or a refusal, goes unsealed alone.
func (c *Client) emit(conn *daemonRelayConn, replyTo string, event protocol.Event, unsealedOnly bool) error {
	payload, err := json.Marshal(event)
	if err != nil {
		return err
	}
	sealed, unsealed := false, true
	if c.Secure != nil && !unsealedOnly {
		sealed, unsealed = c.Secure.Audience()
	}
	if sealed {
		if err := c.sendSealed(conn, replyTo, payload); err != nil {
			return err
		}
	}
	if unsealed {
		envelope := protocol.Envelope{V: protocol.Version, ID: newID(), ReplyTo: replyTo, To: protocol.PeerApp, Payload: payload}
		frame, err := json.Marshal(envelope)
		if err != nil {
			return err
		}
		if len(frame) > maxFrame {
			return fmt.Errorf("daemon: event exceeds websocket frame limit")
		}
		return conn.Send(frame)
	}
	return nil
}

// SendRemoved tells the relay the removed device tokens, the whole list, so
// it refuses them and drops any connected. Not connected, the list goes with
// the next connection.
func (c *Client) SendRemoved(tokens []string) error {
	c.mu.Lock()
	conn := c.ws
	c.mu.Unlock()
	if conn == nil {
		return nil
	}
	return sendRemovedOn(conn, tokens)
}

func sendRemovedOn(conn *daemonRelayConn, tokens []string) error {
	envelope, err := protocol.NewEnvelope(newID(), protocol.PeerRelay,
		protocol.Control{Type: protocol.CtlRemovedDevices, Tokens: tokens})
	if err != nil {
		return err
	}
	frame, err := json.Marshal(envelope)
	if err != nil {
		return err
	}
	return conn.Send(frame)
}

// ErrNoRelay is PairCode's error while the daemon isn't connected to the
// relay.
var ErrNoRelay = errors.New("daemon: not connected to the relay")

// pairCodeTimeout bounds the wait for the relay's answer.
const pairCodeTimeout = 15 * time.Second

// PairCode asks the relay for a pairing code over the live connection and
// waits for its answer: a code and its token, or the relay's reason.
func (c *Client) PairCode(ctx context.Context) (protocol.Control, error) {
	envelope, err := protocol.NewEnvelope(newID(), protocol.PeerRelay,
		protocol.Control{Type: protocol.CtlPairRequest})
	if err != nil {
		return protocol.Control{}, err
	}
	frame, err := json.Marshal(envelope)
	if err != nil {
		return protocol.Control{}, err
	}
	answer := make(chan protocol.Control, 1)
	c.mu.Lock()
	conn := c.ws
	if conn != nil {
		if c.pairing == nil {
			c.pairing = map[string]chan protocol.Control{}
		}
		c.pairing[envelope.ID] = answer
	}
	c.mu.Unlock()
	if conn == nil {
		return protocol.Control{}, ErrNoRelay
	}
	defer func() {
		c.mu.Lock()
		delete(c.pairing, envelope.ID)
		c.mu.Unlock()
	}()
	if err := conn.Send(frame); err != nil {
		return protocol.Control{}, err
	}
	ctx, cancel := context.WithTimeout(ctx, pairCodeTimeout)
	defer cancel()
	select {
	case control := <-answer:
		if control.Type != protocol.CtlPairCode {
			if control.Message == "" {
				control.Message = "the relay didn't give a code"
			}
			return protocol.Control{}, errors.New(control.Message)
		}
		return control, nil
	case <-ctx.Done():
		return protocol.Control{}, errors.New("the relay didn't answer in time")
	}
}

// Run maintains the relay connection until ctx is cancelled, dispatching app
// requests to the handler.
func (c *Client) Run(
	ctx context.Context,
	handler func(context.Context, string, protocol.Request) protocol.Event,
) error {
	backoff := minBackoff

	for {
		if ctx.Err() != nil {
			return nil
		}

		attemptStarted := time.Now()
		err := c.connectOnce(ctx, handler)
		if ctx.Err() != nil {
			return nil
		}

		if c.OnStatus != nil {
			detail := "reconnecting"
			if err != nil {
				detail = err.Error()
			}
			c.OnStatus(false, detail)
		}
		// A connection that stayed healthy has paid off the previous failures;
		// do not make the next routine network handover inherit a 30-second wait.
		if time.Since(attemptStarted) >= 30*time.Second {
			backoff = minBackoff
		}

		// Jittered backoff: without it, every daemon reconnects in lockstep
		// after a relay redeploy and stampedes it.
		jitter := time.Duration(rand.Int64N(int64(backoff / 2)))
		select {
		case <-ctx.Done():
			return nil
		case <-time.After(backoff + jitter):
		}
		backoff = min(backoff*2, maxBackoff)
	}
}

func (c *Client) connectOnce(
	ctx context.Context,
	handler func(context.Context, string, protocol.Request) protocol.Event,
) error {
	dialCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()

	c.mu.Lock()
	token := c.token
	c.mu.Unlock()
	ws, resp, err := websocket.Dial(dialCtx, c.url+"/ws/daemon", &websocket.DialOptions{
		HTTPHeader: http.Header{"Authorization": []string{"Bearer " + token}},
	})
	if err != nil {
		return err
	}
	ws.SetReadLimit(maxFrame)

	// Reset all pairings may have given this Mac a new identity while it
	// dialed: a connection as the old one would let the old devices back.
	c.mu.Lock()
	if c.token != token {
		c.mu.Unlock()
		_ = ws.Close(websocket.StatusNormalClosure, "identity changed")
		return errors.New("daemon: relay identity changed while connecting")
	}
	conn := newDaemonRelayConn(ws)
	conn.limit = frameLimit(resp)
	c.ws = conn
	c.mu.Unlock()
	connectionCtx, stopConnection := context.WithCancel(ctx)
	devices := map[string]struct{}{}
	dispatch := newRequestDispatch(connectionCtx, handler,
		func(replyTo string, event protocol.Event) { c.sendReplyOn(conn, replyTo, event) })
	defer func() {
		stopConnection()
		dispatch.close()
		if c.Secure != nil {
			c.Secure.Disconnected()
		}
		lost := c.OnDeviceUnreachable
		if lost == nil {
			lost = c.OnDeviceDisconnected
		}
		if lost != nil {
			for deviceID := range devices {
				lost(deviceID)
			}
		}
		c.mu.Lock()
		if c.ws == conn {
			c.ws = nil
		}
		c.mu.Unlock()
		_ = conn.Close()
	}()

	// The removed devices first: the relay drops them before the session
	// list below reaches every device on the account. An empty list is sent
	// too, so a relay that remembered an older one forgets it.
	if c.RemovedTokens != nil {
		_ = sendRemovedOn(conn, c.RemovedTokens())
	}

	if c.OnStatus != nil {
		c.OnStatus(true, c.url)
	}

	// Send the current session list immediately: a phone that reconnects
	// should see agents without waiting for the next discovery tick.
	if event := handler(connectionCtx, "", protocol.Request{Type: protocol.ReqListSessions}); event.Type != "" {
		_ = c.Send(event)
	}
	for {
		_, data, err := ws.Read(ctx)
		if err != nil {
			return err
		}

		var envelope protocol.Envelope
		if json.Unmarshal(data, &envelope) != nil {
			continue
		}
		if envelope.V != protocol.Version {
			return fmt.Errorf("daemon: relay uses incompatible protocol version %d", envelope.V)
		}

		if envelope.To == protocol.PeerRelay {
			if disconnected := c.handleControl(envelope); disconnected != "" {
				delete(devices, disconnected)
			}
			continue
		}
		if envelope.To != protocol.PeerDaemon {
			continue
		}
		if envelope.From == "" {
			continue
		}
		// A removed device: the relay drops it on hearing the list, and this
		// is for anything that got through before.
		if c.Refused != nil && c.Refused(envelope.From) {
			c.refuseOn(conn, envelope.ID, protocol.Event{Type: protocol.EvtError, Error: "this device was removed from this Mac"})
			continue
		}
		devices[envelope.From] = struct{}{}
		if c.OnDeviceSeen != nil {
			c.OnDeviceSeen(envelope.From)
		}

		if envelope.Sealed != nil {
			if c.Secure == nil {
				continue
			}
			req, err := c.Secure.Unseal(envelope.From, envelope)
			if err != nil {
				// Open a session again: the phone that sealed this will, and
				// anything else is told nothing it didn't know.
				c.refuseOn(conn, envelope.ID, protocol.Event{Type: protocol.EvtE2EReopen, Error: err.Error()})
				continue
			}
			// A sealed message's images are sealed too: one left unsealed
			// with the relay could be swapped for another.
			if len(req.UploadKeys) != len(req.UploadIDs) || slices.Contains(req.UploadKeys, "") {
				// Answered sealed: the phone believes nothing else from a Mac
				// it seals with.
				refusal := protocol.Event{Type: protocol.EvtError, Error: "a sealed message's images must be sealed too"}
				if req.ClientID != "" {
					refusal = protocol.Event{Type: protocol.EvtSendResult, SessionID: req.SessionID, ClientID: req.ClientID,
						Status: protocol.StatusFailed, Error: refusal.Error}
				}
				c.sendReplyOn(conn, envelope.ID, refusal)
				continue
			}
			dispatch.dispatch(envelope.From, envelope.ID, req)
			continue
		}
		req, err := DecodeRequest(envelope.Payload)
		if err != nil {
			continue
		}
		// Keys travel sealed or not at all.
		req.UploadKeys = nil
		if c.Secure != nil {
			if req.Type == protocol.ReqE2EOpen {
				answer, err := c.Secure.Open(envelope.From, req.E2E)
				if err != nil {
					answer = protocol.Event{Type: protocol.EvtError, Error: err.Error()}
				}
				c.refuseOn(conn, envelope.ID, answer)
				continue
			}
			if err := c.Secure.Unsealed(envelope.From); err != nil {
				c.refuseOn(conn, envelope.ID, protocol.Event{Type: protocol.EvtError, Error: err.Error()})
				continue
			}
		}
		dispatch.dispatch(envelope.From, envelope.ID, req)
	}
}

// queuedInOrder reports the requests that run one at a time, in the order
// they arrived. Stop is the exception: it exists to cut short whatever is
// running, so it must not wait behind a send whose images are still being
// collected. The session's action lock still keeps it from landing in the
// middle of another action's keystrokes.
func queuedInOrder(kind protocol.RequestType) bool {
	return requestMutatesSession(kind) && kind != protocol.ReqInterrupt
}

type daemonRequestJob struct {
	req      protocol.Request
	replyTo  string
	deviceID string
}

// runOrderedMutationQueue is deliberately a single consumer. Terminal and API
// actions are not safely repeatable, and preserving their websocket arrival
// order is more important than parallelizing a user's button taps.
func runOrderedMutationQueue(
	ctx context.Context,
	jobs <-chan daemonRequestJob,
	handler func(context.Context, string, protocol.Request) protocol.Event,
	reply func(string, protocol.Event),
	release func(),
) {
	for job := range jobs {
		if ctx.Err() == nil {
			event := handler(ctx, job.deviceID, job.req)
			if event.Type != "" {
				reply(job.replyTo, event)
			}
		}
		release()
	}
}

func (c *Client) handleControl(envelope protocol.Envelope) string {
	var control protocol.Control
	if json.Unmarshal(envelope.Payload, &control) != nil {
		return ""
	}
	// An answer to a pairing request goes to the request waiting for it.
	if control.Type == protocol.CtlPairCode || control.Type == protocol.CtlError {
		c.mu.Lock()
		answer := c.pairing[envelope.ReplyTo]
		c.mu.Unlock()
		if answer != nil {
			select {
			case answer <- control:
			default:
			}
			return ""
		}
	}
	if control.Type == protocol.CtlPaired && c.Secure != nil {
		c.Secure.Redeemed(control.Code, control.TokenID)
		return ""
	}
	if control.Type == protocol.CtlPairCode && c.OnPairCode != nil {
		c.OnPairCode(control.Code, control.Token, time.UnixMilli(control.ExpiresAt))
	}
	if control.Type == protocol.CtlAppDisconnected && control.DeviceID != "" {
		if c.Secure != nil {
			c.Secure.Left(control.DeviceID)
		}
		if c.OnDeviceDisconnected != nil {
			c.OnDeviceDisconnected(control.DeviceID)
		}
		return control.DeviceID
	}
	return ""
}

func (c *Client) sendReplyOn(conn *daemonRelayConn, replyTo string, event protocol.Event) {
	_ = c.emit(conn, replyTo, event, false)
}

// refuseOn answers a request unsealed: it couldn't be taken, so nothing
// sealed is owed to it.
func (c *Client) refuseOn(conn *daemonRelayConn, replyTo string, event protocol.Event) {
	_ = c.emit(conn, replyTo, event, true)
}

var (
	errRelayConnectionClosed = errors.New("daemon: relay connection closed")
	errRelayQueueFull        = errors.New("daemon: relay outbound queue full")
)

// daemonSocket is the write half used by daemonRelayConn. The narrow contract
// makes slow-writer and ordering behavior deterministic to test.
type daemonSocket interface {
	Write(context.Context, websocket.MessageType, []byte) error
	Ping(context.Context) error
	CloseNow() error
}

// daemonRelayConn is the single writer for one relay websocket. Daemon event
// producers enqueue without performing network I/O; one goroutine preserves
// event/reply order and owns both data writes and keepalive pings.
// frameLimit is the largest frame the relay takes from this daemon: what it
// said as the connection opened, within reason, or maxFrame.
func frameLimit(resp *http.Response) int {
	if resp == nil {
		return maxFrame
	}
	said, err := strconv.Atoi(resp.Header.Get(protocol.MaxFrameHeader))
	if err != nil || said < maxFrame {
		return maxFrame
	}
	return min(said, 8<<20)
}

type daemonRelayConn struct {
	// limit is the largest frame the relay takes: frameLimit.
	limit       int
	ws          daemonSocket
	outbound    chan []byte
	done        chan struct{}
	close       sync.Once
	queueMu     sync.Mutex
	queuedBytes int
}

func newDaemonRelayConn(ws daemonSocket) *daemonRelayConn {
	return newDaemonRelayConnWithQueue(ws, relayOutboundQueue)
}

func newDaemonRelayConnWithQueue(ws daemonSocket, capacity int) *daemonRelayConn {
	conn := &daemonRelayConn{
		ws: ws, outbound: make(chan []byte, capacity), done: make(chan struct{}), limit: maxFrame,
	}
	go conn.writeLoop()
	return conn
}

func (c *daemonRelayConn) Send(frame []byte) error {
	select {
	case <-c.done:
		return errRelayConnectionClosed
	default:
	}
	c.queueMu.Lock()
	if c.queuedBytes > relayOutboundBytes-len(frame) {
		c.queueMu.Unlock()
		_ = c.Close()
		return errRelayQueueFull
	}
	c.queuedBytes += len(frame)
	select {
	case c.outbound <- frame:
		c.queueMu.Unlock()
		select {
		case <-c.done:
			return errRelayConnectionClosed
		default:
			return nil
		}
	default:
		c.queuedBytes -= len(frame)
		c.queueMu.Unlock()
		_ = c.Close()
		return errRelayQueueFull
	}
}

func (c *daemonRelayConn) Close() error {
	c.close.Do(func() {
		close(c.done)
		_ = c.ws.CloseNow()
	})
	return nil
}

func (c *daemonRelayConn) writeLoop() {
	ticker := time.NewTicker(relayPingInterval)
	defer ticker.Stop()
	for {
		select {
		case <-c.done:
			return
		default:
		}
		select {
		case <-c.done:
			return
		case frame := <-c.outbound:
			ctx, cancel := context.WithTimeout(context.Background(), writeTimeout)
			err := c.ws.Write(ctx, websocket.MessageText, frame)
			cancel()
			c.queueMu.Lock()
			c.queuedBytes -= len(frame)
			c.queueMu.Unlock()
			if err != nil {
				_ = c.Close()
				return
			}
		case <-ticker.C:
			ctx, cancel := context.WithTimeout(context.Background(), writeTimeout)
			err := c.ws.Ping(ctx)
			cancel()
			if err != nil {
				_ = c.Close()
				return
			}
		}
	}
}

func normalizeWS(raw string) string {
	raw = strings.TrimRight(strings.TrimSpace(raw), "/")
	switch {
	case strings.HasPrefix(raw, "https://"):
		return "wss://" + strings.TrimPrefix(raw, "https://")
	case strings.HasPrefix(raw, "http://"):
		return "ws://" + strings.TrimPrefix(raw, "http://")
	case strings.HasPrefix(raw, "ws://"), strings.HasPrefix(raw, "wss://"):
		return raw
	default:
		return "wss://" + raw
	}
}

func newID() string {
	return fmt.Sprintf("%d-%d", time.Now().UnixMilli(), rand.Int64N(1<<24))
}
