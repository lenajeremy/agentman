package relay

import (
	"fmt"
	"net"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	// maxTrackedSeen bounds the in-memory 24h/7d unique-account and
	// unique-device rolling windows so an open public relay never grows
	// unboundedly under throwaway account floods.
	maxTrackedSeen = 100_000
	window24h      = 24 * time.Hour
	window7d       = 7 * 24 * time.Hour
)

// StatsSnapshot is a point-in-time aggregate view of relay health and usage.
//
// It contains only aggregate counts and byte totals — never account IDs,
// device tokens, IP addresses, or message content.
type StatsSnapshot struct {
	Version       string    `json:"version"`
	StartedAt     time.Time `json:"startedAt"`
	UptimeSeconds int64     `json:"uptimeSeconds"`

	// Users (distinct accounts, i.e. daemon identities).
	AccountsConnected int `json:"accountsConnected"`
	AccountsActive24h int `json:"accountsActive24h"`
	AccountsActive7d  int `json:"accountsActive7d"`

	// Connected sockets and deduplicated physical devices.
	DaemonsConnected          int `json:"daemonsConnected"`
	AppsConnected             int `json:"appsConnected"`
	UniqueAppDevicesConnected int `json:"uniqueAppDevicesConnected"`
	UniqueDevicesConnected    int `json:"uniqueDevicesConnected"`
	UniqueDevicesActive24h    int `json:"uniqueDevicesActive24h"`
	UniqueDevicesActive7d     int `json:"uniqueDevicesActive7d"`

	// Live auxiliary state.
	TunnelsActive       int `json:"tunnelsActive"`
	UploadsPending      int `json:"uploadsPending"`
	UploadsPendingBytes int `json:"uploadsPendingBytes"`

	// Cumulative traffic counters since process start.
	Bytes  BytesStats  `json:"bytes"`
	Frames FramesStats `json:"frames"`
	Events EventStats  `json:"events"`

	// Process health.
	Goroutines    int    `json:"goroutines"`
	MemAllocBytes uint64 `json:"memAllocBytes"`
	MemSysBytes   uint64 `json:"memSysBytes"`
}

// BytesStats breaks down cumulative payload bytes through the relay.
type BytesStats struct {
	WSFromDaemons int64 `json:"wsFromDaemons"`
	WSToApps      int64 `json:"wsToApps"`
	WSFromApps    int64 `json:"wsFromApps"`
	WSToDaemons   int64 `json:"wsToDaemons"`
	UploadIn      int64 `json:"uploadIn"`
	UploadOut     int64 `json:"uploadOut"`
	TunnelIn      int64 `json:"tunnelIn"`
	TunnelOut     int64 `json:"tunnelOut"`
	TotalIn       int64 `json:"totalIn"`
	TotalOut      int64 `json:"totalOut"`
	Total         int64 `json:"total"`
}

// FramesStats tracks WebSocket frames forwarded and dropped.
type FramesStats struct {
	FromDaemons int64 `json:"fromDaemons"`
	FromApps    int64 `json:"fromApps"`
	Total       int64 `json:"total"`
	Dropped     int64 `json:"dropped"`
}

// EventStats tracks cumulative connection, pairing, upload, and tunnel counts.
type EventStats struct {
	DaemonConnections int64 `json:"daemonConnections"`
	AppConnections    int64 `json:"appConnections"`
	PairingsCreated   int64 `json:"pairingsCreated"`
	PairingsRedeemed  int64 `json:"pairingsRedeemed"`
	PairingsFailed    int64 `json:"pairingsFailed"`
	Uploads           int64 `json:"uploads"`
	TunnelsOpened     int64 `json:"tunnelsOpened"`
}

// relayMetrics records lock-free cumulative traffic counters and bounded
// rolling windows for unique active accounts and unique active devices.
type relayMetrics struct {
	startedAt time.Time
	now       func() time.Time

	wsBytesFromDaemons atomic.Int64
	wsBytesToApps      atomic.Int64
	wsBytesFromApps    atomic.Int64
	wsBytesToDaemons   atomic.Int64
	uploadBytesIn      atomic.Int64
	uploadBytesOut     atomic.Int64
	tunnelBytesIn      atomic.Int64
	tunnelBytesOut     atomic.Int64

	framesFromDaemons atomic.Int64
	framesFromApps    atomic.Int64
	framesDropped     atomic.Int64

	daemonConnections atomic.Int64
	appConnections    atomic.Int64
	pairingsCreated   atomic.Int64
	pairingsRedeemed  atomic.Int64
	pairingsFailed    atomic.Int64
	uploads           atomic.Int64
	tunnelsOpened     atomic.Int64

	seenMu       sync.Mutex
	seenAccounts map[AccountID]time.Time
	seenDevices  map[string]time.Time
}

func newRelayMetrics() *relayMetrics {
	now := time.Now
	return &relayMetrics{
		startedAt:    now(),
		now:          now,
		seenAccounts: map[AccountID]time.Time{},
		seenDevices:  map[string]time.Time{},
	}
}

func (m *relayMetrics) recordDaemonConnect(account AccountID) {
	m.daemonConnections.Add(1)
	m.touch(account, "d:"+string(account))
}

func (m *relayMetrics) recordAppConnect(account AccountID, deviceKey string) {
	m.appConnections.Add(1)
	m.touch(account, "a:"+deviceKey)
}

func (m *relayMetrics) touch(account AccountID, deviceKey string) {
	now := m.now()
	m.seenMu.Lock()
	touchBounded(m.seenAccounts, account, now)
	if deviceKey != "" {
		touchBounded(m.seenDevices, deviceKey, now)
	}
	m.seenMu.Unlock()
}

func touchBounded[K comparable](entries map[K]time.Time, key K, now time.Time) {
	if _, ok := entries[key]; !ok && len(entries) >= maxTrackedSeen {
		cutoff := now.Add(-window7d)
		var oldestKey K
		var oldest time.Time
		haveOldest := false
		for k, seen := range entries {
			if seen.Before(cutoff) {
				delete(entries, k)
				continue
			}
			if !haveOldest || seen.Before(oldest) {
				oldestKey, oldest, haveOldest = k, seen, true
			}
		}
		if len(entries) >= maxTrackedSeen && haveOldest {
			delete(entries, oldestKey)
		}
	}
	entries[key] = now
}

func (m *relayMetrics) activeCounts(now time.Time) (acc24h, acc7d, dev24h, dev7d int) {
	cut24 := now.Add(-window24h)
	cut7 := now.Add(-window7d)

	m.seenMu.Lock()
	defer m.seenMu.Unlock()

	for k, seen := range m.seenAccounts {
		if seen.Before(cut7) {
			delete(m.seenAccounts, k)
			continue
		}
		acc7d++
		if !seen.Before(cut24) {
			acc24h++
		}
	}
	for k, seen := range m.seenDevices {
		if seen.Before(cut7) {
			delete(m.seenDevices, k)
			continue
		}
		dev7d++
		if !seen.Before(cut24) {
			dev24h++
		}
	}
	return acc24h, acc7d, dev24h, dev7d
}

// appDeviceKey returns a stable per-install device key for deduplicating
// multiple connections from the same paired phone or browser.
func appDeviceKey(account AccountID, pairing, tokenID, connName string) string {
	switch {
	case pairing != "":
		return string(account) + ":" + pairing
	case tokenID != "":
		return string(account) + ":" + tokenID
	default:
		return connName
	}
}

// appDeviceKeyFromConnection extracts the same stable per-install device key
// from a hub connection name (account-p<pairing>-t<token>-<moment>).
func appDeviceKeyFromConnection(account AccountID, connName string) string {
	parts := strings.Split(connName, "-")
	if len(parts) >= 3 && len(parts[1]) == 17 && parts[1][0] == 'p' {
		return string(account) + ":" + parts[1]
	}
	if tok := TokenOfConnection(connName); tok != "" {
		return string(account) + ":" + tok
	}
	return connName
}

// Stats returns a point-in-time aggregate snapshot of relay health and usage.
func (s *Server) Stats() StatsSnapshot {
	now := s.metrics.now()
	daemons, appConns, accountsConnected, uniqueAppDevices := s.hub.ConnectionStats()

	// Refresh active timestamps for currently connected accounts/devices so
	// long-lived sockets stay counted in the 24h and 7d active windows even
	// if they opened days ago.
	s.hub.TouchActive(func(account AccountID, deviceKey string) {
		s.metrics.touch(account, deviceKey)
	})
	acc24h, acc7d, dev24h, dev7d := s.metrics.activeCounts(now)

	uploadsPending, uploadsPendingBytes := s.uploads.pending()
	tunnelsActive := s.tunnels.count()

	wsFromDaemons := s.metrics.wsBytesFromDaemons.Load()
	wsToApps := s.metrics.wsBytesToApps.Load()
	wsFromApps := s.metrics.wsBytesFromApps.Load()
	wsToDaemons := s.metrics.wsBytesToDaemons.Load()
	uploadIn := s.metrics.uploadBytesIn.Load()
	uploadOut := s.metrics.uploadBytesOut.Load()
	tunnelIn := s.metrics.tunnelBytesIn.Load()
	tunnelOut := s.metrics.tunnelBytesOut.Load()
	totalIn := wsFromDaemons + wsFromApps + uploadIn + tunnelIn
	totalOut := wsToApps + wsToDaemons + uploadOut + tunnelOut

	framesFromDaemons := s.metrics.framesFromDaemons.Load()
	framesFromApps := s.metrics.framesFromApps.Load()

	var mem runtime.MemStats
	runtime.ReadMemStats(&mem)

	uptime := int64(now.Sub(s.metrics.startedAt).Seconds())
	if uptime < 0 {
		uptime = 0
	}

	return StatsSnapshot{
		Version:                   s.version,
		StartedAt:                 s.metrics.startedAt.UTC(),
		UptimeSeconds:             uptime,
		AccountsConnected:         accountsConnected,
		AccountsActive24h:         acc24h,
		AccountsActive7d:          acc7d,
		DaemonsConnected:          daemons,
		AppsConnected:             appConns,
		UniqueAppDevicesConnected: uniqueAppDevices,
		UniqueDevicesConnected:    daemons + uniqueAppDevices,
		UniqueDevicesActive24h:    dev24h,
		UniqueDevicesActive7d:     dev7d,
		TunnelsActive:             tunnelsActive,
		UploadsPending:            uploadsPending,
		UploadsPendingBytes:       uploadsPendingBytes,
		Bytes: BytesStats{
			WSFromDaemons: wsFromDaemons,
			WSToApps:      wsToApps,
			WSFromApps:    wsFromApps,
			WSToDaemons:   wsToDaemons,
			UploadIn:      uploadIn,
			UploadOut:     uploadOut,
			TunnelIn:      tunnelIn,
			TunnelOut:     tunnelOut,
			TotalIn:       totalIn,
			TotalOut:      totalOut,
			Total:         totalIn + totalOut,
		},
		Frames: FramesStats{
			FromDaemons: framesFromDaemons,
			FromApps:    framesFromApps,
			Total:       framesFromDaemons + framesFromApps,
			Dropped:     s.metrics.framesDropped.Load(),
		},
		Events: EventStats{
			DaemonConnections: s.metrics.daemonConnections.Load(),
			AppConnections:    s.metrics.appConnections.Load(),
			PairingsCreated:   s.metrics.pairingsCreated.Load(),
			PairingsRedeemed:  s.metrics.pairingsRedeemed.Load(),
			PairingsFailed:    s.metrics.pairingsFailed.Load(),
			Uploads:           s.metrics.uploads.Load(),
			TunnelsOpened:     s.metrics.tunnelsOpened.Load(),
		},
		Goroutines:    runtime.NumGoroutine(),
		MemAllocBytes: mem.Alloc,
		MemSysBytes:   mem.Sys,
	}
}

// Prometheus formats the snapshot in standard Prometheus text exposition format.
func (snap StatsSnapshot) Prometheus() string {
	var b strings.Builder
	gauge := func(name, help string, val int64) {
		fmt.Fprintf(&b, "# HELP %s %s\n# TYPE %s gauge\n%s %d\n", name, help, name, name, val)
	}
	counter := func(name, help string, val int64) {
		fmt.Fprintf(&b, "# HELP %s %s\n# TYPE %s counter\n%s %d\n", name, help, name, name, val)
	}

	gauge("agentman_relay_accounts_active", "Distinct accounts currently connected to the relay.", int64(snap.AccountsConnected))
	gauge("agentman_relay_accounts_24h", "Distinct accounts active in the last 24 hours.", int64(snap.AccountsActive24h))
	gauge("agentman_relay_accounts_7d", "Distinct accounts active in the last 7 days.", int64(snap.AccountsActive7d))
	gauge("agentman_relay_daemons_connected", "Currently connected daemon sockets.", int64(snap.DaemonsConnected))
	gauge("agentman_relay_apps_connected", "Currently connected app sockets.", int64(snap.AppsConnected))
	gauge("agentman_relay_devices_connected", "Unique connected devices (daemons plus unique paired app devices).", int64(snap.UniqueDevicesConnected))
	gauge("agentman_relay_devices_24h", "Unique devices active in the last 24 hours.", int64(snap.UniqueDevicesActive24h))
	gauge("agentman_relay_devices_7d", "Unique devices active in the last 7 days.", int64(snap.UniqueDevicesActive7d))
	gauge("agentman_relay_tunnels_active", "Active preview tunnels.", int64(snap.TunnelsActive))
	gauge("agentman_relay_uploads_pending", "Uncollected image uploads buffered in memory.", int64(snap.UploadsPending))
	gauge("agentman_relay_uploads_pending_bytes", "Total bytes of uncollected image uploads buffered in memory.", int64(snap.UploadsPendingBytes))
	gauge("agentman_relay_uptime_seconds", "Seconds since the relay process started.", snap.UptimeSeconds)
	gauge("agentman_relay_goroutines", "Current number of Go goroutines.", int64(snap.Goroutines))
	gauge("agentman_relay_memory_alloc_bytes", "Current heap bytes allocated.", int64(snap.MemAllocBytes))

	fmt.Fprintf(&b, "# HELP agentman_relay_bytes_total Cumulative payload bytes transferred through the relay.\n# TYPE agentman_relay_bytes_total counter\n")
	fmt.Fprintf(&b, "agentman_relay_bytes_total{direction=\"ws_from_daemons\"} %d\n", snap.Bytes.WSFromDaemons)
	fmt.Fprintf(&b, "agentman_relay_bytes_total{direction=\"ws_to_apps\"} %d\n", snap.Bytes.WSToApps)
	fmt.Fprintf(&b, "agentman_relay_bytes_total{direction=\"ws_from_apps\"} %d\n", snap.Bytes.WSFromApps)
	fmt.Fprintf(&b, "agentman_relay_bytes_total{direction=\"ws_to_daemons\"} %d\n", snap.Bytes.WSToDaemons)
	fmt.Fprintf(&b, "agentman_relay_bytes_total{direction=\"upload_in\"} %d\n", snap.Bytes.UploadIn)
	fmt.Fprintf(&b, "agentman_relay_bytes_total{direction=\"upload_out\"} %d\n", snap.Bytes.UploadOut)
	fmt.Fprintf(&b, "agentman_relay_bytes_total{direction=\"tunnel_in\"} %d\n", snap.Bytes.TunnelIn)
	fmt.Fprintf(&b, "agentman_relay_bytes_total{direction=\"tunnel_out\"} %d\n", snap.Bytes.TunnelOut)

	fmt.Fprintf(&b, "# HELP agentman_relay_frames_total Cumulative WebSocket frames handled by the relay.\n# TYPE agentman_relay_frames_total counter\n")
	fmt.Fprintf(&b, "agentman_relay_frames_total{direction=\"from_daemons\"} %d\n", snap.Frames.FromDaemons)
	fmt.Fprintf(&b, "agentman_relay_frames_total{direction=\"from_apps\"} %d\n", snap.Frames.FromApps)
	counter("agentman_relay_frames_dropped_total", "Cumulative WebSocket frames dropped due to slow consumers.", snap.Frames.Dropped)

	fmt.Fprintf(&b, "# HELP agentman_relay_connections_total Cumulative WebSocket connections accepted.\n# TYPE agentman_relay_connections_total counter\n")
	fmt.Fprintf(&b, "agentman_relay_connections_total{role=\"daemon\"} %d\n", snap.Events.DaemonConnections)
	fmt.Fprintf(&b, "agentman_relay_connections_total{role=\"app\"} %d\n", snap.Events.AppConnections)

	fmt.Fprintf(&b, "# HELP agentman_relay_pairings_total Cumulative pairing operations.\n# TYPE agentman_relay_pairings_total counter\n")
	fmt.Fprintf(&b, "agentman_relay_pairings_total{outcome=\"created\"} %d\n", snap.Events.PairingsCreated)
	fmt.Fprintf(&b, "agentman_relay_pairings_total{outcome=\"redeemed\"} %d\n", snap.Events.PairingsRedeemed)
	fmt.Fprintf(&b, "agentman_relay_pairings_total{outcome=\"failed\"} %d\n", snap.Events.PairingsFailed)

	counter("agentman_relay_uploads_total", "Cumulative image uploads accepted.", snap.Events.Uploads)
	counter("agentman_relay_tunnels_opened_total", "Cumulative preview tunnels opened.", snap.Events.TunnelsOpened)

	return b.String()
}

// countingConn wraps a net.Conn to count payload bytes read and written.
type countingConn struct {
	net.Conn
	in  *atomic.Int64
	out *atomic.Int64
}

func (c *countingConn) Read(p []byte) (int, error) {
	n, err := c.Conn.Read(p)
	if n > 0 {
		c.in.Add(int64(n))
	}
	return n, err
}

func (c *countingConn) Write(p []byte) (int, error) {
	n, err := c.Conn.Write(p)
	if n > 0 {
		c.out.Add(int64(n))
	}
	return n, err
}
