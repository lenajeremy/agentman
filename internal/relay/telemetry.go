package relay

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	defaultOTLPInterval   = 30 * time.Second
	defaultReportInterval = 5 * time.Minute
	telemetryHTTPTimeout  = 10 * time.Second
)

// TelemetryConfig controls optional metrics and analytics reporting.
//
// All fields are read automatically from Pier's injected environment variables
// (OTEL_EXPORTER_OTLP_* and PIER_EVENTS_*) when deployed on Pier, or can be
// configured explicitly on any host.
type TelemetryConfig struct {
	// OTLPEndpoint is the base OpenTelemetry OTLP HTTP endpoint
	// (e.g. https://pier.thesunset.live/otlp). Metrics are posted to /v1/metrics.
	OTLPEndpoint string
	// OTLPHeaders holds parsed key=value headers from OTEL_EXPORTER_OTLP_HEADERS.
	OTLPHeaders map[string]string
	// ServiceName names the OTLP service.name resource attribute.
	ServiceName string
	// OTLPInterval controls how often OTLP metric snapshots are pushed.
	OTLPInterval time.Duration

	// PierEventsURL and PierEventsToken post aggregate usage events to Pier's
	// built-in Analytics tab (auto-injected on every Pier deploy).
	PierEventsURL   string
	PierEventsToken string
	// ReportInterval controls both Pier analytics events and structured stats
	// log summaries.
	ReportInterval time.Duration

	// Client optionally overrides the HTTP client (for tests).
	Client *http.Client
}

// TelemetryFromEnv constructs a TelemetryConfig from standard Pier / OTLP
// environment variables.
func TelemetryFromEnv() TelemetryConfig {
	cfg := TelemetryConfig{
		OTLPEndpoint:    strings.TrimRight(strings.TrimSpace(os.Getenv("OTEL_EXPORTER_OTLP_ENDPOINT")), "/"),
		OTLPHeaders:     parseOTLPHeaders(os.Getenv("OTEL_EXPORTER_OTLP_HEADERS")),
		ServiceName:     strings.TrimSpace(os.Getenv("OTEL_SERVICE_NAME")),
		OTLPInterval:    parseDurationEnv("AGENTMAN_METRICS_INTERVAL", defaultOTLPInterval),
		PierEventsURL:   strings.TrimSpace(os.Getenv("PIER_EVENTS_URL")),
		PierEventsToken: strings.TrimSpace(os.Getenv("PIER_EVENTS_TOKEN")),
		ReportInterval:  parseDurationEnv("AGENTMAN_STATS_LOG_INTERVAL", defaultReportInterval),
	}
	if cfg.ServiceName == "" {
		cfg.ServiceName = "agentman-relay"
	}
	return cfg
}

func parseDurationEnv(name string, fallback time.Duration) time.Duration {
	raw := strings.TrimSpace(os.Getenv(name))
	if raw == "" {
		return fallback
	}
	d, err := time.ParseDuration(raw)
	if err != nil || d <= 0 {
		return fallback
	}
	return d
}

// parseOTLPHeaders parses the W3C / OpenTelemetry OTEL_EXPORTER_OTLP_HEADERS
// syntax: comma-separated key=value pairs with optional URL percent-encoding.
func parseOTLPHeaders(raw string) map[string]string {
	out := map[string]string{}
	for _, pair := range strings.Split(raw, ",") {
		pair = strings.TrimSpace(pair)
		if pair == "" {
			continue
		}
		k, v, ok := strings.Cut(pair, "=")
		if !ok {
			continue
		}
		k = strings.TrimSpace(k)
		v = strings.TrimSpace(v)
		if decoded, err := url.QueryUnescape(v); err == nil {
			v = decoded
		}
		if k != "" && v != "" {
			out[k] = v
		}
	}
	return out
}

// Telemetry periodically exports aggregate relay health and usage metrics to
// OpenTelemetry OTLP (Prometheus/Grafana on Pier), Pier Analytics events, and
// structured stdout logs.
type Telemetry struct {
	server *Server
	log    *slog.Logger
	cfg    TelemetryConfig
	client *http.Client

	mu       sync.Mutex
	lastSnap StatsSnapshot
	hasLast  bool

	otlpWarned  bool
	eventWarned bool

	done chan struct{}
}

// StartTelemetry launches the background telemetry loops and returns a handle
// whose Stop method flushes a final snapshot before returning.
func StartTelemetry(ctx context.Context, server *Server, log *slog.Logger, cfg TelemetryConfig) *Telemetry {
	if log == nil {
		log = slog.Default()
	}
	if cfg.OTLPInterval <= 0 {
		cfg.OTLPInterval = defaultOTLPInterval
	}
	if cfg.ReportInterval <= 0 {
		cfg.ReportInterval = defaultReportInterval
	}
	if cfg.ServiceName == "" {
		cfg.ServiceName = "agentman-relay"
	}
	client := cfg.Client
	if client == nil {
		client = &http.Client{Timeout: telemetryHTTPTimeout}
	}
	t := &Telemetry{
		server: server,
		log:    log,
		cfg:    cfg,
		client: client,
		done:   make(chan struct{}),
	}

	var sinks []string
	if cfg.OTLPEndpoint != "" {
		sinks = append(sinks, "otlp")
	}
	if cfg.PierEventsURL != "" && cfg.PierEventsToken != "" {
		sinks = append(sinks, "pier_events")
	}
	sinks = append(sinks, "logs")
	log.Info("relay telemetry started",
		"sinks", strings.Join(sinks, ","),
		"reportInterval", cfg.ReportInterval.String(),
	)

	go t.run(ctx)
	return t
}

// Wait blocks until telemetry shutdown and final flush complete.
func (t *Telemetry) Wait() {
	<-t.done
}

func (t *Telemetry) run(ctx context.Context) {
	defer close(t.done)

	var otlpCh <-chan time.Time
	if t.cfg.OTLPEndpoint != "" {
		otlpTicker := time.NewTicker(t.cfg.OTLPInterval)
		defer otlpTicker.Stop()
		otlpCh = otlpTicker.C
		// Push an initial point immediately on startup so dashboards populate.
		t.pushOTLP(ctx, t.server.Stats())
	}

	reportTicker := time.NewTicker(t.cfg.ReportInterval)
	defer reportTicker.Stop()

	for {
		select {
		case <-ctx.Done():
			flushCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			snap := t.server.Stats()
			if t.cfg.OTLPEndpoint != "" {
				t.pushOTLP(flushCtx, snap)
			}
			t.reportSummary(flushCtx, snap)
			cancel()
			return
		case <-otlpCh:
			t.pushOTLP(ctx, t.server.Stats())
		case <-reportTicker.C:
			t.reportSummary(ctx, t.server.Stats())
		}
	}
}

func (t *Telemetry) reportSummary(ctx context.Context, snap StatsSnapshot) {
	t.mu.Lock()
	prev := t.lastSnap
	hadLast := t.hasLast
	t.lastSnap = snap
	t.hasLast = true
	t.mu.Unlock()

	var deltaIn, deltaOut, deltaWSFromDaemons, deltaWSFromApps, deltaUpload, deltaTunnel int64
	var deltaFrames, deltaDropped, deltaUploads, deltaPairings int64
	if hadLast {
		deltaIn = maxInt64(0, snap.Bytes.TotalIn-prev.Bytes.TotalIn)
		deltaOut = maxInt64(0, snap.Bytes.TotalOut-prev.Bytes.TotalOut)
		deltaWSFromDaemons = maxInt64(0, snap.Bytes.WSFromDaemons-prev.Bytes.WSFromDaemons)
		deltaWSFromApps = maxInt64(0, snap.Bytes.WSFromApps-prev.Bytes.WSFromApps)
		deltaUpload = maxInt64(0, (snap.Bytes.UploadIn+snap.Bytes.UploadOut)-(prev.Bytes.UploadIn+prev.Bytes.UploadOut))
		deltaTunnel = maxInt64(0, (snap.Bytes.TunnelIn+snap.Bytes.TunnelOut)-(prev.Bytes.TunnelIn+prev.Bytes.TunnelOut))
		deltaFrames = maxInt64(0, snap.Frames.Total-prev.Frames.Total)
		deltaDropped = maxInt64(0, snap.Frames.Dropped-prev.Frames.Dropped)
		deltaUploads = maxInt64(0, snap.Events.Uploads-prev.Events.Uploads)
		deltaPairings = maxInt64(0, snap.Events.PairingsRedeemed-prev.Events.PairingsRedeemed)
	} else {
		deltaIn = snap.Bytes.TotalIn
		deltaOut = snap.Bytes.TotalOut
		deltaWSFromDaemons = snap.Bytes.WSFromDaemons
		deltaWSFromApps = snap.Bytes.WSFromApps
		deltaUpload = snap.Bytes.UploadIn + snap.Bytes.UploadOut
		deltaTunnel = snap.Bytes.TunnelIn + snap.Bytes.TunnelOut
		deltaFrames = snap.Frames.Total
		deltaDropped = snap.Frames.Dropped
		deltaUploads = snap.Events.Uploads
		deltaPairings = snap.Events.PairingsRedeemed
	}
	deltaTotal := deltaIn + deltaOut

	t.log.Info("relay stats",
		"accountsConnected", snap.AccountsConnected,
		"accounts24h", snap.AccountsActive24h,
		"accounts7d", snap.AccountsActive7d,
		"daemonsConnected", snap.DaemonsConnected,
		"appsConnected", snap.AppsConnected,
		"uniqueDevicesConnected", snap.UniqueDevicesConnected,
		"uniqueDevices24h", snap.UniqueDevicesActive24h,
		"bytesTotal", snap.Bytes.Total,
		"bytesDelta", deltaTotal,
		"framesTotal", snap.Frames.Total,
		"framesDropped", snap.Frames.Dropped,
		"tunnelsActive", snap.TunnelsActive,
		"goroutines", snap.Goroutines,
		"memAllocMB", snap.MemAllocBytes/(1024*1024),
	)

	if t.cfg.PierEventsURL == "" || t.cfg.PierEventsToken == "" {
		return
	}

	memMB := float64(snap.MemAllocBytes) / (1024 * 1024)
	events := []pierEvent{
		{
			Name:  "relay_accounts_active",
			Value: float64(snap.AccountsConnected),
			Props: map[string]any{
				"accounts_24h":      snap.AccountsActive24h,
				"accounts_7d":       snap.AccountsActive7d,
				"daemons_connected": snap.DaemonsConnected,
				"apps_connected":    snap.AppsConnected,
			},
		},
		{
			Name:  "relay_devices_connected",
			Value: float64(snap.UniqueDevicesConnected),
			Props: map[string]any{
				"devices_24h":           snap.UniqueDevicesActive24h,
				"devices_7d":            snap.UniqueDevicesActive7d,
				"daemons_connected":     snap.DaemonsConnected,
				"app_devices_connected": snap.UniqueAppDevicesConnected,
			},
		},
		{
			Name:  "relay_bytes",
			Value: float64(deltaTotal),
			Props: map[string]any{
				"bytes_in_delta":        deltaIn,
				"bytes_out_delta":       deltaOut,
				"ws_from_daemons_delta": deltaWSFromDaemons,
				"ws_from_apps_delta":    deltaWSFromApps,
				"upload_bytes_delta":    deltaUpload,
				"tunnel_bytes_delta":    deltaTunnel,
				"bytes_total":           snap.Bytes.Total,
				"frames_delta":          deltaFrames,
				"frames_dropped_delta":  deltaDropped,
				"uploads_delta":         deltaUploads,
				"pairings_delta":        deltaPairings,
				"tunnels_active":        snap.TunnelsActive,
				"goroutines":            snap.Goroutines,
				"mem_alloc_mb":          int64(memMB),
			},
		},
	}

	if err := t.sendPierEvents(ctx, events); err != nil {
		if !t.eventWarned {
			t.eventWarned = true
			t.log.Warn("pier analytics event export failed", "error", err)
		}
	} else {
		t.eventWarned = false
	}
}

type pierEvent struct {
	Name  string         `json:"name"`
	Value float64        `json:"value"`
	Props map[string]any `json:"props,omitempty"`
}

func (t *Telemetry) sendPierEvents(ctx context.Context, events []pierEvent) error {
	body, err := json.Marshal(events)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, t.cfg.PierEventsURL, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+t.cfg.PierEventsToken)

	resp, err := t.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return fmt.Errorf("status %d: %s", resp.StatusCode, strings.TrimSpace(string(msg)))
	}
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
	return nil
}

func (t *Telemetry) pushOTLP(ctx context.Context, snap StatsSnapshot) {
	payload, err := encodeOTLPMetrics(t.cfg.ServiceName, snap, time.Now())
	if err != nil {
		return
	}
	endpoint := t.cfg.OTLPEndpoint
	if !strings.HasSuffix(endpoint, "/v1/metrics") {
		endpoint += "/v1/metrics"
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(payload))
	if err != nil {
		return
	}
	req.Header.Set("Content-Type", "application/json")
	for k, v := range t.cfg.OTLPHeaders {
		req.Header.Set(k, v)
	}
	resp, err := t.client.Do(req)
	if err != nil {
		if !t.otlpWarned {
			t.otlpWarned = true
			t.log.Warn("otlp metrics export failed", "error", err)
		}
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		if !t.otlpWarned {
			t.otlpWarned = true
			t.log.Warn("otlp metrics export rejected", "status", resp.StatusCode, "body", strings.TrimSpace(string(msg)))
		}
		return
	}
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
	t.otlpWarned = false
}

// encodeOTLPMetrics builds an OTLP/HTTP JSON ExportMetricsServiceRequest
// payload matching protobuf-JSON encoding (uint64/int64 fields as strings)
// accepted directly by Pier's /otlp/v1/metrics endpoint and Prometheus OTLP.
func encodeOTLPMetrics(serviceName string, snap StatsSnapshot, now time.Time) ([]byte, error) {
	nowNano := strconv.FormatInt(now.UnixNano(), 10)
	startNano := strconv.FormatInt(snap.StartedAt.UnixNano(), 10)

	attr := func(k, v string) map[string]any {
		return map[string]any{
			"key":   k,
			"value": map[string]any{"stringValue": v},
		}
	}
	dp := func(val int64, attrs ...map[string]any) map[string]any {
		p := map[string]any{
			"startTimeUnixNano": startNano,
			"timeUnixNano":      nowNano,
			"asInt":             strconv.FormatInt(val, 10),
		}
		if len(attrs) > 0 {
			p["attributes"] = attrs
		}
		return p
	}
	gauge := func(name, unit string, val int64) map[string]any {
		m := map[string]any{
			"name": name,
			"gauge": map[string]any{
				"dataPoints": []map[string]any{
					{
						"timeUnixNano": nowNano,
						"asInt":        strconv.FormatInt(val, 10),
					},
				},
			},
		}
		if unit != "" {
			m["unit"] = unit
		}
		return m
	}
	sum := func(name, unit string, points ...map[string]any) map[string]any {
		m := map[string]any{
			"name": name,
			"sum": map[string]any{
				"aggregationTemporality": 2, // AGGREGATION_TEMPORALITY_CUMULATIVE
				"isMonotonic":            true,
				"dataPoints":             points,
			},
		}
		if unit != "" {
			m["unit"] = unit
		}
		return m
	}

	metrics := []map[string]any{
		gauge("agentman_relay_accounts_active", "", int64(snap.AccountsConnected)),
		gauge("agentman_relay_accounts_24h", "", int64(snap.AccountsActive24h)),
		gauge("agentman_relay_accounts_7d", "", int64(snap.AccountsActive7d)),
		gauge("agentman_relay_daemons_connected", "", int64(snap.DaemonsConnected)),
		gauge("agentman_relay_apps_connected", "", int64(snap.AppsConnected)),
		gauge("agentman_relay_devices_connected", "", int64(snap.UniqueDevicesConnected)),
		gauge("agentman_relay_devices_24h", "", int64(snap.UniqueDevicesActive24h)),
		gauge("agentman_relay_devices_7d", "", int64(snap.UniqueDevicesActive7d)),
		gauge("agentman_relay_tunnels_active", "", int64(snap.TunnelsActive)),
		gauge("agentman_relay_uploads_pending", "", int64(snap.UploadsPending)),
		gauge("agentman_relay_uploads_pending_bytes", "", int64(snap.UploadsPendingBytes)),
		gauge("agentman_relay_uptime_seconds", "", snap.UptimeSeconds),
		gauge("agentman_relay_goroutines", "", int64(snap.Goroutines)),
		gauge("agentman_relay_memory_alloc_bytes", "", int64(snap.MemAllocBytes)),
		sum("agentman_relay_bytes_total", "",
			dp(snap.Bytes.WSFromDaemons, attr("direction", "ws_from_daemons")),
			dp(snap.Bytes.WSToApps, attr("direction", "ws_to_apps")),
			dp(snap.Bytes.WSFromApps, attr("direction", "ws_from_apps")),
			dp(snap.Bytes.WSToDaemons, attr("direction", "ws_to_daemons")),
			dp(snap.Bytes.UploadIn, attr("direction", "upload_in")),
			dp(snap.Bytes.UploadOut, attr("direction", "upload_out")),
			dp(snap.Bytes.TunnelIn, attr("direction", "tunnel_in")),
			dp(snap.Bytes.TunnelOut, attr("direction", "tunnel_out")),
		),
		sum("agentman_relay_frames_total", "",
			dp(snap.Frames.FromDaemons, attr("direction", "from_daemons")),
			dp(snap.Frames.FromApps, attr("direction", "from_apps")),
		),
		sum("agentman_relay_frames_dropped_total", "", dp(snap.Frames.Dropped)),
		sum("agentman_relay_connections_total", "",
			dp(snap.Events.DaemonConnections, attr("role", "daemon")),
			dp(snap.Events.AppConnections, attr("role", "app")),
		),
		sum("agentman_relay_pairings_total", "",
			dp(snap.Events.PairingsCreated, attr("outcome", "created")),
			dp(snap.Events.PairingsRedeemed, attr("outcome", "redeemed")),
			dp(snap.Events.PairingsFailed, attr("outcome", "failed")),
		),
		sum("agentman_relay_uploads_total", "", dp(snap.Events.Uploads)),
		sum("agentman_relay_tunnels_opened_total", "", dp(snap.Events.TunnelsOpened)),
	}

	req := map[string]any{
		"resourceMetrics": []map[string]any{
			{
				"resource": map[string]any{
					"attributes": []map[string]any{
						attr("service.name", serviceName),
						attr("service.version", snap.Version),
					},
				},
				"scopeMetrics": []map[string]any{
					{
						"scope": map[string]any{
							"name":    "github.com/lenajeremy/agentman/internal/relay",
							"version": snap.Version,
						},
						"metrics": metrics,
					},
				},
			},
		},
	}
	return json.Marshal(req)
}

func maxInt64(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}
