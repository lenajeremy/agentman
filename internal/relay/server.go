package relay

import (
	"context"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/netip"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/lenajeremy/agentman/internal/e2e"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/tunnel"
)

const (
	// maxFrame bounds a single message. Generous enough for a page of
	// scrollback with long tool output, small enough to bound memory per
	// connection.
	maxFrame = 4 << 20
	// maxDaemonFrame bounds a frame from a daemon: maxFrame, and room for
	// sealing it, which makes it a third bigger. The daemon is told it as
	// it connects.
	maxDaemonFrame = 6 << 20
	// App requests contain at most a 64 KiB message plus envelope metadata.
	// Daemon events may legitimately be much larger, but accepting 4 MiB from
	// an app only increases relay/daemon allocation exposure.
	maxAppFrame = 128 << 10
	// writeTimeout stops one unresponsive peer from pinning a goroutine.
	writeTimeout = 10 * time.Second
	// Each connection gets a short burst buffer. When it fills, the connection
	// is dropped and can recover through reconnect/history instead of retaining
	// an unbounded transcript in the relay.
	outboundQueueSize     = 16
	maxOutboundQueueBytes = 8 << 20
	// A daemon's queue holds its phones' requests, which are small and come
	// in bursts: a home screen asks about every finished agent at once. At
	// 16, one phone's burst cut the Mac off from every phone, which then
	// said it was offline. The byte budget above still bounds it.
	daemonQueueSize = 256
	// pingInterval keeps NAT and load-balancer idle timers from silently
	// dropping a connection that is simply quiet — common on mobile networks.
	pingInterval = 30 * time.Second
	// A hard ceiling turns connection floods into a bounded 503 response rather
	// than an out-of-memory crash. Normal deployments remain far below it.
	maxRelayConnections = 10_000
	// Daemon authentication is intentionally self-sovereign: any random token
	// creates an isolated account. Without a per-client ceiling that also means
	// one IP can occupy every global websocket slot with throwaway accounts.
	maxConnectionsPerClient = 128
	// Pairing requests are unauthenticated until their body has been read. Keep
	// both their lifetime and aggregate resource use bounded so slow clients
	// cannot pin an arbitrary number of HTTP connections and goroutines.
	maxConcurrentPairingRequests = 64
	pairingBodyReadTimeout       = 5 * time.Second
	// A full-size image on a slow phone connection, with room to spare: 4 MiB
	// in 60 s is 70 KiB/s. An upload slower than that is better retried.
	uploadBodyReadTimeout = 60 * time.Second
	// Uploads being read at once, across every account. Each holds at most
	// one image (4 MiB), so this bounds them to 256 MiB however many accounts
	// are sending.
	maxConcurrentUploads = 64
)

// Server is the relay's HTTP surface.
type Server struct {
	hub *Hub
	// secret signs device tokens. It is the only persistent configuration the
	// relay needs, and it is supplied by the environment, never stored here.
	secret string
	log    *slog.Logger
	// version is reported by /health for debugging deployments.
	version string
	// statsToken protects GET /stats. Empty disables the endpoint (404).
	statsToken string
	metrics    *relayMetrics

	// Failed pairing attempts are charged to the caller who made them, so one
	// person guessing badly never affects anyone else. The global ceiling is a
	// backstop against sheer volume from a large botnet, set high enough that
	// real pairing never meets it.
	perClientFailures *limiter
	globalFailures    *limiter
	// Pairing creation is authenticated only by possession of a daemon token,
	// and accounts are intentionally self-sovereign rather than registered.
	// That means any caller can mint an account of its own, so creation needs a
	// separate resource-abuse limit even though redeeming codes is protected
	// against guessing below.
	perClientPairings *limiter
	globalPairings    *limiter
	// pairingRequests limits the unauthenticated POST /pair handlers, including
	// requests that are still trickling in their bodies. pairingReadTimeout is
	// a field so focused tests can exercise the deadline without sleeping for
	// the production timeout.
	pairingRequests    chan struct{}
	pairingReadTimeout time.Duration
	// trustProxy says whether X-Forwarded-For may be believed. See clientKey.
	trustProxy        bool
	connections       chan struct{}
	connectionMu      sync.Mutex
	clientConnections map[string]int

	// previews is nil unless EnablePreviews was called; tunnels and links are
	// refused until then.
	previews        *previewOrigin
	tunnels         *tunnelRegistry
	previewRequests *limiter
	// uploads holds images in flight from a phone to a daemon. See uploads.go
	// for why they travel beside the websocket rather than through it.
	uploads *uploadStore
	// uploadRequests bounds the upload bodies being read at once, and
	// uploadReadTimeout how long one may take. Fields so tests can shrink them.
	uploadRequests    chan struct{}
	uploadReadTimeout time.Duration
	// beforeDaemonRegistered runs between a daemon's websocket handshake and
	// its registration. Nil in production; tests use it to widen that window,
	// which is where a client can already think it is connected while apps
	// are still told the daemon is offline.
	beforeDaemonRegistered func()
	// afterAppHelloDecided runs once a connecting app's hello reflects the
	// daemon's state. Nil in production; tests use it to connect a daemon at
	// that moment.
	afterAppHelloDecided func()
}

// NewServer builds a relay.
//
// Set trustProxy only when something in front of this process overwrites
// X-Forwarded-For — a managed host like Railway, or a reverse proxy configured
// to do so. Setting it on a directly exposed relay lets every caller forge
// their own rate-limit bucket.
func NewServer(secret, version string, log *slog.Logger, trustProxy bool) *Server {
	if log == nil {
		log = slog.Default()
	}
	return &Server{
		hub:                NewHub(),
		secret:             secret,
		log:                log,
		version:            version,
		metrics:            newRelayMetrics(),
		perClientFailures:  newLimiter(10, time.Minute),
		globalFailures:     newLimiter(2000, time.Minute),
		perClientPairings:  newLimiter(30, time.Minute),
		globalPairings:     newLimiter(5000, time.Minute),
		pairingRequests:    make(chan struct{}, maxConcurrentPairingRequests),
		pairingReadTimeout: pairingBodyReadTimeout,
		trustProxy:         trustProxy,
		connections:        make(chan struct{}, maxRelayConnections),
		clientConnections:  map[string]int{},
		tunnels:            newTunnelRegistry(),
		uploads:            newUploadStore(),
		uploadRequests:     make(chan struct{}, maxConcurrentUploads),
		uploadReadTimeout:  uploadBodyReadTimeout,
		previewRequests:    newLimiter(previewRequestsPerMinute, time.Minute),
	}
}

// EnableStats exposes GET /stats (JSON, or ?format=prometheus) behind a
// static bearer token. Public GET /health stays unchanged and reveals no
// usage counts.
func (s *Server) EnableStats(token string) {
	s.statsToken = strings.TrimSpace(token)
}

// Handler returns the routes.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /health", s.handleHealth)
	mux.HandleFunc("GET /stats", s.handleStats)
	mux.HandleFunc("GET /ws/daemon", s.handleDaemon)
	mux.HandleFunc("GET /ws/app", s.handleApp)
	mux.HandleFunc("POST /pair", s.handlePair)
	mux.HandleFunc("POST /pair/code", s.handlePairCode)
	mux.HandleFunc("POST /upload", s.handleUpload)
	mux.HandleFunc("GET /upload/{id}", s.handleUploadFetch)
	mux.HandleFunc("GET "+tunnel.Path, s.handleTunnel)
	api := withCORS(mux)

	// Preview links are told apart by Host, not path: each link is served at
	// the root of its own subdomain, because dev servers load assets from
	// absolute paths like /assets/app.js that a path prefix would break. They
	// also skip withCORS on purpose — the app behind a link sets its own.
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if s.previews != nil {
			if id, ok := s.previews.match(r.Host); ok {
				s.servePreview(w, r, id)
				return
			}
		}
		api.ServeHTTP(w, r)
	})
}

// withCORS allows browser clients to reach the HTTP endpoints.
//
// Permissive by design and safe here: every endpoint authenticates with a
// bearer token or a single-use pairing code, and the relay sets no cookies, so
// there is no ambient authority for another origin to ride on. Without this a
// web client cannot pair at all, since the browser blocks the cross-origin
// request before the relay ever sees it.
func withCORS(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
		w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type")
		w.Header().Set("Access-Control-Max-Age", "86400")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// handlePairCode issues a pairing code to a daemon.
//
// This is HTTP rather than a websocket control frame on purpose: a daemon that
// had to open a socket to request a code would replace its own live connection
// (one daemon per account, newest wins), knocking the real daemon offline every
// time the user ran `am pair`.
func (s *Server) handlePairCode(w http.ResponseWriter, r *http.Request) {
	token := bearerHeader(r)
	if token == "" {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "missing daemon token"})
		return
	}
	client := s.clientKey(r)
	now := time.Now()
	if !s.perClientPairings.allow("ip:"+client, now) || !s.globalPairings.allow("", now) {
		writeJSON(w, http.StatusTooManyRequests, map[string]string{
			"error": "too many pairing codes requested — wait a minute and try again",
		})
		return
	}
	// Derived, not looked up: the relay can issue a code for a daemon it has
	// never seen, with nothing stored on either side.
	account := DeriveAccount(token)

	secrets, err := s.hub.NewPairing(account)
	if err != nil {
		if errors.Is(err, ErrPairingCapacity) {
			writeJSON(w, http.StatusServiceUnavailable, map[string]string{
				"error": "the relay is temporarily at pairing capacity — try again shortly",
			})
			return
		}
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "could not generate a code"})
		return
	}
	s.metrics.pairingsCreated.Add(1)
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, map[string]any{
		"code":      secrets.Code,
		"token":     secrets.Token,
		"expiresAt": time.Now().Add(PairingCodeTTL).UnixMilli(),
	})
}

// handleHealth answers the deployment health check. It is public, so it says
// only that the relay is up and which build: connection and pairing counts
// let anyone watch the public relay's user base, and counting pairings walked
// the whole map under the hub's lock on every request.
func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	writeJSON(w, http.StatusOK, map[string]any{
		"status":  "ok",
		"version": s.version,
		"storage": "none",
	})
}

// handleStats serves aggregate relay usage and health metrics to an operator
// holding AGENTMAN_STATS_TOKEN. Disabled (404) when no token is configured.
func (s *Server) handleStats(w http.ResponseWriter, r *http.Request) {
	if s.statsToken == "" {
		http.NotFound(w, r)
		return
	}
	given := bearerHeader(r)
	if len(given) != len(s.statsToken) || subtle.ConstantTimeCompare([]byte(given), []byte(s.statsToken)) != 1 {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "unauthorized"})
		return
	}
	snap := s.Stats()
	w.Header().Set("Cache-Control", "no-store")
	if strings.EqualFold(strings.TrimSpace(r.URL.Query().Get("format")), "prometheus") {
		w.Header().Set("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
		w.WriteHeader(http.StatusOK)
		_, _ = io.WriteString(w, snap.Prometheus())
		return
	}
	writeJSON(w, http.StatusOK, snap)
}

// handlePair exchanges a pairing code for a device token.
func (s *Server) handlePair(w http.ResponseWriter, r *http.Request) {
	select {
	case s.pairingRequests <- struct{}{}:
		defer func() { <-s.pairingRequests }()
	default:
		w.Header().Set("Retry-After", "1")
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{
			"error": "the relay is temporarily at pairing capacity — try again shortly",
		})
		return
	}

	// A server-wide ReadTimeout would also expire long-lived websocket
	// connections. Scope the deadline to this unauthenticated request body and
	// clear it as soon as the complete JSON document has been consumed.
	controller := http.NewResponseController(w)
	if err := controller.SetReadDeadline(time.Now().Add(s.pairingReadTimeout)); err != nil {
		w.Header().Set("Connection", "close")
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{
			"error": "could not safely read pairing request",
		})
		return
	}

	var body struct {
		Code     string `json:"code"`
		DeviceID string `json:"deviceId"`
	}
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096))
	if err := decoder.Decode(&body); err != nil {
		w.Header().Set("Connection", "close")
		if isTimeout(err) {
			writeJSON(w, http.StatusRequestTimeout, map[string]string{"error": "pairing request timed out"})
			return
		}
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid body"})
		return
	}
	// Reaching EOF proves a chunked client finished its body and prevents a
	// valid JSON prefix followed by an indefinitely slow suffix from escaping
	// the deadline. It also rejects multiple JSON documents.
	var extra json.RawMessage
	if err := decoder.Decode(&extra); err != io.EOF {
		w.Header().Set("Connection", "close")
		if isTimeout(err) {
			writeJSON(w, http.StatusRequestTimeout, map[string]string{"error": "pairing request timed out"})
			return
		}
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid body"})
		return
	}
	_ = controller.SetReadDeadline(time.Time{})

	code := strings.ReplaceAll(strings.TrimSpace(body.Code), " ", "")

	// A scanned token carries 128 bits, so guessing it is not a threat and
	// there is nothing to rate limit. Recognising it by shape rather than by a
	// flag from the caller matters: otherwise anyone could claim this path and
	// skip the limits that protect the typed code.
	if IsPairingToken(code) {
		account, found, online := s.hub.RedeemPairingCodeIfOnline(code)
		if !found {
			s.metrics.pairingsFailed.Add(1)
			writeJSON(w, http.StatusForbidden, map[string]string{
				"error": "this pairing has expired — scan a fresh code",
			})
			return
		}
		if !online {
			s.metrics.pairingsFailed.Add(1)
			writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": computerAway})
			return
		}
		s.issueDeviceToken(w, account, body.DeviceID, code)
		return
	}

	client := "ip:" + s.clientKey(r)
	now := time.Now()
	if !s.perClientFailures.reserve(client, now) {
		s.metrics.pairingsFailed.Add(1)
		writeJSON(w, http.StatusTooManyRequests, map[string]string{
			"error": "too many pairing attempts — wait a minute and try a fresh code",
		})
		return
	}
	if !s.globalFailures.reserve("", now) {
		s.perClientFailures.release(client, now, false)
		s.metrics.pairingsFailed.Add(1)
		writeJSON(w, http.StatusTooManyRequests, map[string]string{
			"error": "too many pairing attempts — wait a minute and try a fresh code",
		})
		return
	}

	account, found, online := s.hub.RedeemPairingCodeIfOnline(code)
	ok := found && online
	// A code found while its computer is away counts as a failed attempt
	// too: it is left for later, and must not be tried for free meanwhile.
	s.perClientFailures.release(client, time.Now(), !ok)
	s.globalFailures.release("", time.Now(), !ok)
	if found && !online {
		s.metrics.pairingsFailed.Add(1)
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": computerAway})
		return
	}
	if !ok {
		s.metrics.pairingsFailed.Add(1)
		// Deliberately vague: distinguishing "wrong" from "expired" would help
		// someone probing the code space more than it helps a real user.
		writeJSON(w, http.StatusForbidden, map[string]string{
			"error": "pairing code is not valid — generate a fresh one with `am pair`",
		})
		return
	}

	s.issueDeviceToken(w, account, body.DeviceID, code)
}

func isTimeout(err error) bool {
	var timeout interface{ Timeout() bool }
	return errors.As(err, &timeout) && timeout.Timeout()
}

// computerAway answers a code whose computer isn't connected: kept, to be
// tried again once it is.
const computerAway = "the computer that made this code isn't connected right now — try again in a moment"

// issueDeviceToken completes a successful pairing.
func (s *Server) issueDeviceToken(w http.ResponseWriter, account AccountID, deviceID, code string) {
	if deviceID == "" {
		deviceID = "device"
	}
	nonce, err := randomToken(12)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "could not issue token"})
		return
	}
	if len(deviceID) > 80 {
		deviceID = deviceID[:80]
	}
	token, err := MintDeviceToken(s.secret, account, deviceID+":"+nonce)
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "could not issue token"})
		return
	}
	// The daemon that asked for the code hears which token it went to,
	// before the phone can connect with it: a phone that typed the code can
	// prove nothing to the Mac itself.
	if _, _, tokenID, err := VerifyDeviceTokenID(s.secret, token); err == nil {
		s.notifyDaemon(account, protocol.Control{Type: protocol.CtlPaired, Code: code, TokenID: tokenID})
	}
	s.metrics.pairingsRedeemed.Add(1)
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, map[string]string{"token": token})
}

/* ------------------------------- websockets ------------------------------ */

var (
	errOutboundClosed    = errors.New("relay: outbound connection closed")
	errOutboundQueueFull = errors.New("relay: outbound queue full")
)

// websocketWriter is the write side of coder/websocket.Conn. Keeping it
// narrow makes queue overflow and write failures deterministic to test without
// weakening the real socket integration tests.
type websocketWriter interface {
	Write(context.Context, websocket.MessageType, []byte) error
	Ping(context.Context) error
	CloseNow() error
}

// outboundFrame is one queued write. wrote, when non-nil, is closed once the
// writer has finished with the frame — successfully or not — so a caller that
// must get a final message out before hanging up can wait for it.
type outboundFrame struct {
	data  []byte
	wrote chan struct{}
}

// wsConn adapts a websocket to the hub's Conn interface. Send only enqueues;
// writeLoop is the sole owner of websocket writes and preserves frame order.
type wsConn struct {
	ws          websocketWriter
	outbound    chan outboundFrame
	done        chan struct{}
	close       sync.Once
	closeErr    error
	queueMu     sync.Mutex
	queuedBytes int
}

func newWSConn(ws websocketWriter) *wsConn {
	return newWSConnWithQueue(ws, outboundQueueSize)
}

// newDaemonConn is a daemon's connection, with room for its phones' bursts.
func newDaemonConn(ws websocketWriter) *wsConn {
	return newWSConnWithQueue(ws, daemonQueueSize)
}

func newWSConnWithQueue(ws websocketWriter, capacity int) *wsConn {
	c := &wsConn{
		ws:       ws,
		outbound: make(chan outboundFrame, capacity),
		done:     make(chan struct{}),
	}
	go c.writeLoop()
	return c
}

func (c *wsConn) Send(frame []byte) error {
	return c.enqueue(outboundFrame{data: frame})
}

// sendAndFlush queues a frame and waits for the writer to be done with it, so
// an immediately following close cannot discard it. Bounded by writeTimeout:
// a peer that has stopped reading must not pin the caller here.
func (c *wsConn) sendAndFlush(frame []byte) {
	wrote := make(chan struct{})
	if err := c.enqueue(outboundFrame{data: frame, wrote: wrote}); err != nil {
		return
	}
	timeout := time.NewTimer(writeTimeout)
	defer timeout.Stop()
	select {
	case <-wrote:
	case <-c.done:
	case <-timeout.C:
	}
}

func (c *wsConn) enqueue(frame outboundFrame) error {
	// Prefer the closed result even when buffer space happens to be available;
	// the second check covers a close racing the enqueue.
	select {
	case <-c.done:
		return errOutboundClosed
	default:
	}
	c.queueMu.Lock()
	if c.queuedBytes > maxOutboundQueueBytes-len(frame.data) {
		c.queueMu.Unlock()
		_ = c.Close()
		return errOutboundQueueFull
	}
	c.queuedBytes += len(frame.data)
	select {
	case c.outbound <- frame:
		c.queueMu.Unlock()
		select {
		case <-c.done:
			return errOutboundClosed
		default:
			return nil
		}
	default:
		c.queuedBytes -= len(frame.data)
		c.queueMu.Unlock()
		select {
		case <-c.done:
			return errOutboundClosed
		default:
			_ = c.Close()
			return errOutboundQueueFull
		}
	}
}

func (c *wsConn) Close() error {
	c.close.Do(func() {
		close(c.done)
		c.closeErr = c.ws.CloseNow()
	})
	return c.closeErr
}

func (c *wsConn) writeLoop() {
	ticker := time.NewTicker(pingInterval)
	defer ticker.Stop()
	for {
		select {
		case <-c.done:
			return
		case frame := <-c.outbound:
			ctx, cancel := context.WithTimeout(context.Background(), writeTimeout)
			err := c.ws.Write(ctx, websocket.MessageText, frame.data)
			cancel()
			c.queueMu.Lock()
			c.queuedBytes -= len(frame.data)
			c.queueMu.Unlock()
			if frame.wrote != nil {
				close(frame.wrote)
			}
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

// accept upgrades the request. subprotocols are the ones this route may
// select; the first a client offers is echoed back, and a browser that offered
// some refuses a handshake that selects none.
func (s *Server) accept(w http.ResponseWriter, r *http.Request, subprotocols ...string) (*websocket.Conn, error) {
	ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{
		// Clients authenticate with a bearer token, never a cookie, so a
		// foreign origin gains nothing by opening the socket.
		InsecureSkipVerify: true,
		Subprotocols:       subprotocols,
	})
	if err != nil {
		return nil, err
	}
	ws.SetReadLimit(maxFrame)
	return ws, nil
}

// handleDaemon serves a daemon connection.
func (s *Server) handleDaemon(w http.ResponseWriter, r *http.Request) {
	// A daemon can always set an Authorization header. Never accept its
	// long-lived root token in the query string, where proxies commonly log it.
	token := bearerHeader(r)
	if token == "" {
		http.Error(w, "missing bearer token", http.StatusUnauthorized)
		return
	}
	// No lookup: the account is derived from the token itself, so the relay
	// serves a daemon it has never seen without storing anything about it.
	account := DeriveAccount(token)
	client := s.clientKey(r)
	if !s.acquireConnection(w, client) {
		return
	}
	defer s.releaseConnection(client)

	w.Header().Set(protocol.MaxFrameHeader, strconv.Itoa(maxDaemonFrame))
	ws, err := s.accept(w, r)
	if err != nil {
		return
	}
	// A daemon publishes history pages and session snapshots legitimately
	// far larger than any app request, and seals them.
	ws.SetReadLimit(maxDaemonFrame)
	conn := newDaemonConn(ws)
	defer conn.Close()

	if s.beforeDaemonRegistered != nil {
		s.beforeDaemonRegistered()
	}
	// A reconnecting daemon replaces its previous socket, so a half-dead
	// connection from a suspended laptop cannot keep owning the account.
	if replaced := s.hub.AddDaemon(account, conn); replaced != nil {
		_ = replaced.Close()
	}
	s.metrics.recordDaemonConnect(account)
	// Logged by an id of the connection's own. The account is a hash of the
	// daemon token, stable for as long as the token is, so logging it on every
	// connect and disconnect kept a per-user presence history in the host's
	// log retention, from a relay that stores nothing.
	connection := newFrameID()
	s.log.Info("daemon connected", "connection", connection)

	s.notifyApps(account, protocol.Control{Type: protocol.CtlDaemonOnline, DaemonOnline: true})

	defer func() {
		// Replacing a stale socket closes its reader. That old handler must not
		// announce "offline" after the replacement already announced "online".
		if s.hub.RemoveDaemon(account, conn) {
			s.notifyApps(account, protocol.Control{
				Type:       protocol.CtlDaemonOffline,
				LastSeenAt: time.Now().UnixMilli(),
			})
			s.log.Info("daemon disconnected", "connection", connection)
		}
	}()

	s.pump(r.Context(), ws, conn, account, protocol.PeerDaemon, "")
}

// handleApp serves a phone connection.
func (s *Server) handleApp(w http.ResponseWriter, r *http.Request) {
	token := appToken(r)
	account, pairing, tokenID, err := VerifyDeviceTokenID(s.secret, token)
	if err != nil {
		http.Error(w, "invalid device token", http.StatusUnauthorized)
		return
	}
	client := s.clientKey(r)
	if !s.acquireConnection(w, client) {
		return
	}
	defer s.releaseConnection(client)

	ws, err := s.accept(w, r, AppSubprotocol)
	if err != nil {
		return
	}
	// An app only ever sends requests, so hold it to the smaller ceiling at the
	// socket itself. pump's length check stays as a second line of defence.
	ws.SetReadLimit(maxAppFrame)
	conn := newWSConn(ws)
	defer conn.Close()

	// Removed by its computer: told so and closed, before it is registered
	// or hears anything. Told over the socket rather than refused with a
	// status, which a phone's WebSocket never sees: it would only know it
	// was offline, and keep trying. The hub checks again as it registers the
	// connection, for a removal that lands in between.
	if s.hub.Removed(account, tokenID) {
		sendFinalControl(conn, "", protocol.Version, protocol.Control{Type: protocol.CtlDeviceRemoved, Message: deviceRemovedMessage})
		_ = ws.Close(websocket.StatusPolicyViolation, "device removed")
		return
	}

	// One connection's name: unique, as the hub keys sockets by it. The
	// pairing in the middle is the same each time this phone connects, which
	// is how the daemon tells one phone back again from another phone.
	// The token follows the pairing, which older daemons read as all they
	// need: account-p<pairing>-t<token>-<moment>.
	deviceID := fmt.Sprintf("%s-%d", account, time.Now().UnixNano())
	if pairing != "" && tokenID != "" {
		deviceID = fmt.Sprintf("%s-%s-%s-%d", account, pairing, tokenID, time.Now().UnixNano())
	} else if pairing != "" {
		deviceID = fmt.Sprintf("%s-%s-%d", account, pairing, time.Now().UnixNano())
	}
	// The hello is queued in the same step that registers the app, so a
	// daemon connecting or leaving at that moment cannot have its status
	// overtaken by a stale hello. See AddAppGreeting.
	added := s.hub.AddAppUnlessRemoved(account, deviceID, tokenID, conn, func(online bool, lastSeen time.Time) {
		hello := protocol.Control{Type: protocol.CtlHello, DaemonOnline: online}
		if !online && !lastSeen.IsZero() {
			hello.LastSeenAt = lastSeen.UnixMilli()
		}
		_ = sendControl(conn, hello)
	})
	if !added {
		sendFinalControl(conn, "", protocol.Version, protocol.Control{Type: protocol.CtlDeviceRemoved, Message: deviceRemovedMessage})
		_ = ws.Close(websocket.StatusPolicyViolation, "device removed")
		return
	}
	s.metrics.recordAppConnect(account, appDeviceKey(account, pairing, tokenID, deviceID))
	defer func() {
		s.hub.RemoveApp(account, deviceID)
		s.notifyDaemon(account, protocol.Control{
			Type: protocol.CtlAppDisconnected, DeviceID: deviceID,
		})
	}()
	if s.afterAppHelloDecided != nil {
		s.afterAppHelloDecided()
	}

	s.pump(r.Context(), ws, conn, account, protocol.PeerApp, deviceID)
}

// pump reads frames from one side and routes them to the other until the
// connection closes.
func (s *Server) pump(
	ctx context.Context,
	ws *websocket.Conn,
	conn Conn,
	account AccountID,
	from protocol.Peer,
	deviceID string,
) {
	for {
		_, data, err := ws.Read(ctx)
		if err != nil {
			return
		}
		if from == protocol.PeerApp && len(data) > maxAppFrame {
			_ = conn.Close()
			return
		}
		switch from {
		case protocol.PeerDaemon:
			s.metrics.wsBytesFromDaemons.Add(int64(len(data)))
			s.metrics.framesFromDaemons.Add(1)
		case protocol.PeerApp:
			s.metrics.wsBytesFromApps.Add(int64(len(data)))
			s.metrics.framesFromApps.Add(1)
		}

		var envelope protocol.Envelope
		if err := json.Unmarshal(data, &envelope); err != nil {
			continue // malformed frames are dropped, not fatal
		}
		if envelope.V != protocol.Version {
			// Say why, in the peer's own version, before hanging up. Without this
			// the close is indistinguishable from a flaky network: the app retries
			// forever showing "offline" and never learns it needs updating.
			// Ordinary Send only queues, and the close below would discard it.
			sendFinalControl(conn, envelope.ID, envelope.V, protocol.Control{
				Type:    protocol.CtlError,
				Message: "unsupported protocol version",
			})
			// Never leave an incompatible daemon registered as online. A policy
			// close makes the deferred hub removal publish offline and prevents the
			// much worse half-compatible state where forms render but answers fail.
			_ = ws.Close(websocket.StatusPolicyViolation, "unsupported protocol version")
			return
		}
		if !allowedDestination(from, envelope.To) {
			_ = sendControlReply(conn, envelope.ID, protocol.Control{
				Type: protocol.CtlError, Message: "frame is addressed to an invalid peer",
			})
			continue
		}

		switch envelope.To {
		case protocol.PeerRelay:
			s.handleControl(conn, account, from, envelope)

		case protocol.PeerDaemon:
			// The sender identity is relay-owned. Overwrite anything the app
			// supplied so one device cannot impersonate another subscription.
			envelope.From = deviceID
			forwarded, err := json.Marshal(envelope)
			if err != nil {
				continue
			}
			if err := s.hub.ToDaemon(account, forwarded); err != nil {
				if errors.Is(err, errOutboundQueueFull) {
					s.metrics.framesDropped.Add(1)
				}
				// Answer immediately rather than buffering: the relay stores
				// nothing, and a prompt failure is more honest than a message
				// that silently arrives an hour later.
				online, lastSeen := s.hub.DaemonOnline(account)
				notice := protocol.Control{}
				if online {
					// A replacement daemon may have won the race after ToDaemon
					// took its snapshot. Do not send a stale offline transition
					// after the replacement's online event.
					notice = protocol.Control{Type: protocol.CtlError, Message: "daemon connection changed; retry the request"}
				} else {
					notice.Type = protocol.CtlDaemonOffline
					if !lastSeen.IsZero() {
						notice.LastSeenAt = lastSeen.UnixMilli()
					}
				}
				_ = sendControlReply(conn, envelope.ID, notice)
			} else {
				s.metrics.wsBytesToDaemons.Add(int64(len(forwarded)))
			}

		case protocol.PeerApp:
			delivered, dropped := s.hub.ToAppsCounted(account, data)
			if delivered > 0 {
				s.metrics.wsBytesToApps.Add(int64(delivered) * int64(len(data)))
			}
			if dropped > 0 {
				s.metrics.framesDropped.Add(int64(dropped))
			}
		}
	}
}

func allowedDestination(from, to protocol.Peer) bool {
	switch from {
	case protocol.PeerDaemon:
		return to == protocol.PeerApp || to == protocol.PeerRelay
	case protocol.PeerApp:
		return to == protocol.PeerDaemon || to == protocol.PeerRelay
	default:
		return false
	}
}

// handleControl answers the small set of frames the relay owns.
func (s *Server) handleControl(conn Conn, account AccountID, from protocol.Peer, envelope protocol.Envelope) {
	var control protocol.Control
	if json.Unmarshal(envelope.Payload, &control) != nil {
		return
	}

	if control.Type == protocol.CtlRemovedDevices {
		// Only the daemon decides which devices are its own.
		if from != protocol.PeerDaemon {
			return
		}
		// Each is told and closed on its own: a stuck phone's write must not
		// hold up the daemon's frames behind it.
		for _, dropped := range s.hub.SetRemoved(account, control.Tokens) {
			go func(conn Conn) {
				sendFinalControl(conn, "", protocol.Version, protocol.Control{Type: protocol.CtlDeviceRemoved, Message: deviceRemovedMessage})
				_ = conn.Close()
			}(dropped)
		}
		return
	}

	if control.Type == protocol.CtlPairRequest {
		// Only a daemon may mint a pairing code. Otherwise anyone holding a
		// device token could issue new ones and widen their own access.
		if from != protocol.PeerDaemon {
			_ = sendControlReply(conn, envelope.ID, protocol.Control{
				Type: protocol.CtlError, Message: "only a daemon can request pairing codes",
			})
			return
		}
		now := time.Now()
		if !s.perClientPairings.allow("account:"+string(account), now) ||
			!s.globalPairings.allow("", now) {
			_ = sendControlReply(conn, envelope.ID, protocol.Control{
				Type: protocol.CtlError, Message: "too many pairing codes requested",
			})
			return
		}
		secrets, err := s.hub.NewPairing(account)
		if err != nil {
			_ = sendControlReply(conn, envelope.ID, protocol.Control{
				Type: protocol.CtlError, Message: "could not generate a code",
			})
			return
		}
		s.metrics.pairingsCreated.Add(1)
		_ = sendControlReply(conn, envelope.ID, protocol.Control{
			Type:      protocol.CtlPairCode,
			Code:      secrets.Code,
			Token:     secrets.Token,
			ExpiresAt: time.Now().Add(PairingCodeTTL).UnixMilli(),
		})
	}
}

// deviceRemovedMessage is what a removed device is told.
const deviceRemovedMessage = "this device was removed from the computer it was paired with — pair it again to use it"

func (s *Server) notifyApps(account AccountID, control protocol.Control) {
	envelope, err := protocol.NewEnvelope(newFrameID(), protocol.PeerApp, control)
	if err != nil {
		return
	}
	// Status frames are addressed to the app but originate here, so they are
	// marked as relay control for the client to distinguish.
	envelope.To = protocol.PeerRelay
	if frame, err := json.Marshal(envelope); err == nil {
		s.hub.ToApps(account, frame)
	}
}

func (s *Server) notifyDaemon(account AccountID, control protocol.Control) {
	envelope, err := protocol.NewEnvelope(newFrameID(), protocol.PeerRelay, control)
	if err != nil {
		return
	}
	if frame, err := json.Marshal(envelope); err == nil {
		_ = s.hub.ToDaemon(account, frame)
	}
}

func (s *Server) acquireConnection(w http.ResponseWriter, client string) bool {
	select {
	case s.connections <- struct{}{}:
	default:
		http.Error(w, "relay connection capacity reached", http.StatusServiceUnavailable)
		return false
	}

	s.connectionMu.Lock()
	defer s.connectionMu.Unlock()
	if s.clientConnections[client] >= maxConnectionsPerClient {
		<-s.connections
		http.Error(w, "client connection capacity reached", http.StatusTooManyRequests)
		return false
	}
	s.clientConnections[client]++
	return true
}

func (s *Server) releaseConnection(client string) {
	s.connectionMu.Lock()
	if remaining := s.clientConnections[client] - 1; remaining > 0 {
		s.clientConnections[client] = remaining
	} else {
		delete(s.clientConnections, client)
	}
	s.connectionMu.Unlock()
	<-s.connections
}

func sendControl(conn Conn, control protocol.Control) error {
	return sendControlReply(conn, "", control)
}

func sendControlReply(conn Conn, replyTo string, control protocol.Control) error {
	return sendControlReplyVersion(conn, replyTo, protocol.Version, control)
}

func controlReplyFrame(replyTo string, version int, control protocol.Control) ([]byte, error) {
	envelope, err := protocol.NewEnvelope(newFrameID(), protocol.PeerRelay, control)
	if err != nil {
		return nil, err
	}
	envelope.V = version
	envelope.ReplyTo = replyTo
	return json.Marshal(envelope)
}

// sendFinalControl delivers one last control frame and waits for it to reach
// the socket, for callers that are about to close. Connections that cannot
// guarantee a flush fall back to a plain queued send.
func sendFinalControl(conn Conn, replyTo string, version int, control protocol.Control) {
	frame, err := controlReplyFrame(replyTo, version, control)
	if err != nil {
		return
	}
	if flusher, ok := conn.(interface{ sendAndFlush([]byte) }); ok {
		flusher.sendAndFlush(frame)
		return
	}
	_ = conn.Send(frame)
}

func sendControlReplyVersion(
	conn Conn,
	replyTo string,
	version int,
	control protocol.Control,
) error {
	frame, err := controlReplyFrame(replyTo, version, control)
	if err != nil {
		return err
	}
	return conn.Send(frame)
}

// clientKey identifies the caller for rate limiting.
//
// Behind a proxy the socket address is the proxy for everyone, so without
// X-Forwarded-For every user shares one bucket and per-caller limiting does
// nothing. Railway overwrites that header with the true peer address —
// verified by sending two different forged values and watching both land in
// the same bucket — so reading it there is both safe and necessary.
//
// It is only safe when a proxy writes it. A relay exposed directly, as
// `docker run -p 8080:8080` gives you, receives whatever the client typed, and
// an attacker varying it per request would mint unlimited buckets. Same
// binary, opposite trust environments, so the operator declares which one this
// is rather than the code guessing.
//
// The right-most address is the one read. A proxy that overwrites the header
// leaves one address, the caller's; one that appends (nginx's
// $proxy_add_x_forwarded_for, most self-hosted setups) adds the caller it saw
// after whatever the caller sent. Reading the left-most, as this once did,
// believed the caller's own text behind an appending proxy, and a fresh
// forged address per request was a fresh bucket of guesses every time.
func (s *Server) clientKey(r *http.Request) string {
	if s.trustProxy {
		if forwarded := strings.Join(r.Header.Values("X-Forwarded-For"), ","); forwarded != "" {
			last := forwarded
			if at := strings.LastIndex(forwarded, ","); at >= 0 {
				last = forwarded[at+1:]
			}
			if key := normalizeIP(strings.TrimSpace(last)); key != "" {
				return key
			}
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		host = r.RemoteAddr
	}
	if key := normalizeIP(host); key != "" {
		return key
	}
	return host
}

// normalizeIP collapses an address to the unit worth rate limiting.
//
// IPv6 is grouped by /64, the smallest block routinely assigned to a single
// subscriber. Keying on a full v6 address would hand one attacker 2^64 free
// buckets, which is not rate limiting at all.
func normalizeIP(raw string) string {
	addr, err := netip.ParseAddr(raw)
	if err != nil {
		return ""
	}
	if addr.Is4() || addr.Is4In6() {
		return addr.Unmap().String()
	}
	prefix, err := addr.Prefix(64)
	if err != nil {
		return addr.String()
	}
	return prefix.String()
}

func bearerHeader(r *http.Request) string {
	header := r.Header.Get("Authorization")
	if after, ok := strings.CutPrefix(header, "Bearer "); ok {
		return strings.TrimSpace(after)
	}
	return ""
}

// The app's socket subprotocols. A browser's WebSocket cannot set an
// Authorization header, but it can offer subprotocols, so the web build offers
// AppSubprotocol and AppTokenSubprotocolPrefix+<device token>. The relay only
// ever selects AppSubprotocol: the token is never echoed back. A device token
// is base64url and '.', all of which are legal in a subprotocol name.
const (
	AppSubprotocol            = "agentman.v1"
	AppTokenSubprotocolPrefix = "agentman.token."
)

// appToken is the device token /ws/app was opened with: the Authorization
// header (native builds), else a token subprotocol (the web build), else the
// query string. Proxies commonly log URLs, so the query string is only kept
// for web builds that predate the subprotocol and should be removed once those
// are gone. Nothing but /ws/app should accept any of these but the header.
func appToken(r *http.Request) string {
	if token := bearerHeader(r); token != "" {
		return token
	}
	if token := subprotocolToken(r); token != "" {
		return token
	}
	return r.URL.Query().Get("token")
}

func subprotocolToken(r *http.Request) string {
	for _, header := range r.Header.Values("Sec-WebSocket-Protocol") {
		for _, offered := range strings.Split(header, ",") {
			if token, ok := strings.CutPrefix(strings.TrimSpace(offered), AppTokenSubprotocolPrefix); ok && token != "" {
				return token
			}
		}
	}
	return ""
}

func writeJSON(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

// handleUpload accepts one image from a paired phone and returns the ticket
// the daemon will present to collect it.
//
// The token is verified before a single byte of the body is read: an
// unauthenticated caller must never be able to make this process allocate.
func (s *Server) handleUpload(w http.ResponseWriter, r *http.Request) {
	// Header only. Both clients of the upload routes set it, and a token in
	// the URL ends up in proxy and access logs.
	account, err := VerifyDeviceToken(s.secret, bearerHeader(r))
	if err != nil {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "invalid device token"})
		return
	}

	// Any caller can pair a throwaway daemon and so hold a device token. An
	// upload that stops sending used to keep its connection and the whole
	// declared 4 MiB for as long as it liked, with no limit on how many. Now
	// there is a slot to wait for, a deadline to finish by, and memory is spent
	// on bytes that arrived rather than the length the client claimed.
	select {
	case s.uploadRequests <- struct{}{}:
		defer func() { <-s.uploadRequests }()
	default:
		w.Header().Set("Retry-After", "2")
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{
			"error": "the relay is receiving too many images right now — try again in a moment",
		})
		return
	}
	// Scoped to this body, as for pairing: a server-wide ReadTimeout would
	// also end long-lived websockets.
	if err := http.NewResponseController(w).SetReadDeadline(time.Now().Add(s.uploadReadTimeout)); err != nil {
		w.Header().Set("Connection", "close")
		writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "could not safely read the upload"})
		return
	}

	body := http.MaxBytesReader(w, r.Body, maxUploadBytes+1)
	defer body.Close()
	// Grown as bytes arrive. The declared length is only a hint, so it sets the
	// first allocation no larger than one read's worth.
	hint := r.ContentLength
	if hint < 0 || hint > 64<<10 {
		hint = 64 << 10
	}
	data := make([]byte, 0, hint)
	buf := make([]byte, 32<<10)
	for {
		n, readErr := body.Read(buf)
		data = append(data, buf[:n]...)
		if len(data) > maxUploadBytes {
			writeJSON(w, http.StatusRequestEntityTooLarge, map[string]string{
				"error": "that image is too large to send",
			})
			return
		}
		if readErr != nil {
			if readErr == io.EOF {
				break
			}
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "could not read the upload"})
			return
		}
	}

	// A sealed upload is a box only the Mac can open: kept as it is, and
	// the Mac decides what it was.
	mime, ok := e2e.SealedUploadType, true
	if r.Header.Get("Content-Type") != e2e.SealedUploadType {
		mime, _, ok = sniffImage(data)
	}
	if !ok {
		writeJSON(w, http.StatusUnsupportedMediaType, map[string]string{
			"error": "only PNG, JPEG, GIF and WebP images can be sent",
		})
		return
	}

	id, err := s.uploads.put(account, mime, data, time.Now())
	if err != nil {
		if errors.Is(err, errUploadCapacity) {
			writeJSON(w, http.StatusInsufficientStorage, map[string]string{
				"error": "too many images in flight — wait for the current ones to arrive",
			})
			return
		}
		writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
		return
	}

	s.metrics.uploads.Add(1)
	s.metrics.uploadBytesIn.Add(int64(len(data)))
	s.metrics.touch(account, "")
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, map[string]any{
		"id":        id,
		"mime":      mime,
		"expiresAt": time.Now().Add(uploadTTL).UnixMilli(),
	})
}

// handleUploadFetch hands one image to the daemon that owns it, and forgets it.
//
// A ticket is good exactly once. The daemon presents its own token, which
// derives the same account the phone uploaded under, so an upload can only
// ever reach the Mac it was addressed to.
func (s *Server) handleUploadFetch(w http.ResponseWriter, r *http.Request) {
	// The daemon's long-lived root token, so header only, as on /ws/daemon.
	token := bearerHeader(r)
	if token == "" {
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "missing daemon token"})
		return
	}
	item, ok := s.uploads.take(DeriveAccount(token), r.PathValue("id"), time.Now())
	if !ok {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": "that image is no longer available"})
		return
	}
	s.metrics.uploadBytesOut.Add(int64(len(item.data)))
	w.Header().Set("Content-Type", item.mime)
	w.Header().Set("Content-Length", strconv.Itoa(len(item.data)))
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(item.data)
}
