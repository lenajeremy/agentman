package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/lenajeremy/agentman/internal/push"
	"github.com/lenajeremy/agentman/internal/speech"
	"github.com/mdp/qrterminal/v3"
	qr "rsc.io/qr"

	"github.com/lenajeremy/agentman/internal/attachments"
	"github.com/lenajeremy/agentman/internal/daemon"
	"github.com/lenajeremy/agentman/internal/hook"
	"github.com/lenajeremy/agentman/internal/knowledge"
	"github.com/lenajeremy/agentman/internal/library"
	"github.com/lenajeremy/agentman/internal/lsp"
	"github.com/lenajeremy/agentman/internal/manager"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/relay"
	"github.com/lenajeremy/agentman/internal/secrets"
	"github.com/lenajeremy/agentman/internal/servers"
	"github.com/lenajeremy/agentman/internal/shellenv"
	"github.com/lenajeremy/agentman/internal/source"
	"github.com/lenajeremy/agentman/internal/tmux"
	"github.com/lenajeremy/agentman/internal/update"
	"github.com/lenajeremy/agentman/internal/webapp"
)

// relayEnv overrides the built-in relay without passing a flag every time.
const relayEnv = "AGENTMAN_RELAY"

const maxPairCodeResponse = 16 * 1024

// DefaultRelay is the public relay, used when nothing else is specified.
//
// The service has no transcript database, but it remains a live trust boundary
// because payloads are not end-to-end encrypted. Users can point at a relay
// they operate themselves, and `-relay none` opts out entirely.
const DefaultRelay = "https://agentman-relay.thesunset.live"

// relayFlagHelp describes the flag consistently across subcommands.
const relayFlagHelp = "relay URL; defaults to the public relay, " +
	"or set " + relayEnv + ". Use \"none\" to run without one."

// resolveRelay applies the precedence: an explicit flag wins, then the
// environment, then the built-in default.
//
// Returning empty means "no relay" — the daemon still watches agents and
// prints locally, which is a legitimate way to run it and the reason an opt
// out exists at all.
func resolveRelay(flagValue string) string {
	url, _ := chooseRelay(flagValue, "")
	return url
}

// chooseRelay is resolveRelay with the relay chosen in Agentman for Mac
// (config.json's relay) between the environment and the default. fixedBy
// names the flag or the variable when one of them chose, as the Mac app
// can't change a relay chosen that way.
func chooseRelay(flagValue, saved string) (url, fixedBy string) {
	value, by := strings.TrimSpace(flagValue), "the -relay flag"
	if value == "" {
		value, by = strings.TrimSpace(os.Getenv(relayEnv)), relayEnv
	}
	if value == "" {
		value, by = strings.TrimSpace(saved), ""
	}
	if value == "" {
		value, by = DefaultRelay, ""
	}
	switch strings.ToLower(value) {
	case "none", "off", "-":
		return "", by
	}
	return value, by
}

// savedRelay is the relay chosen in Agentman for Mac, if any; a config that
// can't be read chooses nothing here, as the daemon reports it later.
func savedRelay(configHome string) string {
	cfg, err := hook.LoadConfig(configHome)
	if err != nil {
		return ""
	}
	return cfg.Relay
}

// normalizeRelayURL accepts websocket-style spelling for convenience but
// returns an HTTP base URL usable by both pairing and the daemon client. A
// bearer grants full control of the user's agents, so plaintext transport is
// permitted only on the same machine.
func normalizeRelayURL(raw string) (string, error) {
	value := strings.TrimRight(strings.TrimSpace(raw), "/")
	if value == "" {
		return "", fmt.Errorf("relay URL is empty")
	}
	if !strings.Contains(value, "://") {
		value = "https://" + value
	}
	parsed, err := url.Parse(value)
	if err != nil || parsed.Host == "" || parsed.Hostname() == "" {
		return "", fmt.Errorf("invalid relay URL %q", raw)
	}
	if parsed.User != nil || parsed.RawQuery != "" || parsed.Fragment != "" ||
		(parsed.Path != "" && parsed.Path != "/") {
		return "", fmt.Errorf("relay URL must contain only a scheme, host, and optional port")
	}
	switch strings.ToLower(parsed.Scheme) {
	case "wss":
		parsed.Scheme = "https"
	case "ws":
		parsed.Scheme = "http"
	case "https", "http":
	default:
		return "", fmt.Errorf("relay URL must use HTTPS or WSS")
	}
	if parsed.Scheme == "http" && !isLoopbackHost(parsed.Hostname()) {
		return "", fmt.Errorf("plaintext relay transport is allowed only on loopback; use HTTPS for %s", parsed.Hostname())
	}
	parsed.Path = ""
	return strings.TrimRight(parsed.String(), "/"), nil
}

func isLoopbackHost(host string) bool {
	if strings.EqualFold(host, "localhost") {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

// printSink reports daemon events to the terminal.
//
// It stands in for a phone: `am serve` without a relay is a complete, useful
// program on its own, and it is how the daemon is exercised before any app
// exists.
type printSink struct {
	mu sync.Mutex
	// quiet suppresses routine state churn once a relay is attached, so the
	// terminal shows connection events rather than a scrolling session list.
	quiet bool
}

func (p *printSink) Send(event protocol.Event) error {
	p.mu.Lock()
	defer p.mu.Unlock()

	switch event.Type {
	case protocol.EvtTurnComplete:
		fmt.Printf("%s 🔔 %s %s\n", stamp(), bold("done "+event.SessionName), dim(event.Preview))
	case protocol.EvtSessionUpdate:
		if p.quiet || event.Session == nil {
			return nil
		}
		fmt.Printf("%s %s %s %s\n", stamp(), stateDot(event.Session.State),
			event.Session.Name, dim(string(event.Session.State)))
	case protocol.EvtSessionGone:
		if !p.quiet {
			fmt.Printf("%s ○ %s\n", stamp(), dim("ended "+shortSessionID(event.SessionID)))
		}
	case protocol.EvtSessions:
		if !p.quiet {
			fmt.Printf("%s %s\n", stamp(), dim(fmt.Sprintf("%d session(s)", len(event.Sessions))))
		}
	case protocol.EvtError:
		fmt.Fprintf(os.Stderr, "%s %s\n", stamp(), dim("warning: "+event.Error))
	}
	return nil
}

// multiSink fans events out to the terminal and the relay at once.
type multiSink struct {
	sinks []daemon.Transport
}

func (m multiSink) Send(event protocol.Event) error {
	for _, sink := range m.sinks {
		_ = sink.Send(event)
	}
	return nil
}

// runServe is the daemon: discovery, hooks, and — when configured — the relay
// connection that a phone reaches it through.
func runServe(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("serve", flag.ExitOnError)
	addrFlag := fs.String("addr", "", "loopback address for agent hook deliveries (persisted for installed hooks)")
	relayFlag := fs.String("relay", "", relayFlagHelp)
	configHome := fs.String("config-home", "", "separate home for Agentman daemon state (useful for a local test daemon)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	relayURL, relayFixedBy := chooseRelay(*relayFlag, savedRelay(*configHome))
	if relayURL != "" {
		var err error
		relayURL, err = normalizeRelayURL(relayURL)
		if err != nil {
			return err
		}
	}

	if *configHome == "" {
		if err := refuseBesideService(); err != nil {
			return err
		}
	}
	tuneCollector()
	// Started by the service at login, am serve has none of the environment
	// a terminal would have given it; the login shell's puts it back, for
	// itself and every agent it starts.
	if inService() {
		if env, fresh, err := serviceShellEnv(ctx, *configHome); err != nil {
			fmt.Printf("%s\n", dim("service    couldn't read your shell's environment ("+err.Error()+"); agents get launchd's"))
		} else {
			shellenv.Apply(env)
			source := "your shell's environment"
			if !fresh {
				source = "your shell's saved environment"
			}
			fmt.Printf("%s\n", dim("service    running at login, with "+source))
		}
	}

	// The relay identity apart from the hooks' token, once; see
	// hook.EnsureRelayIdentity.
	cfg, relayToken, err := hook.EnsureRelayIdentity(*configHome)
	if err != nil {
		return err
	}
	addr := cfg.ListenAddr()
	if strings.TrimSpace(*addrFlag) != "" {
		addr = strings.TrimSpace(*addrFlag)
	}
	if err := hook.ValidateAddr(addr); err != nil {
		return err
	}
	store, err := hook.NewStore(*configHome)
	if err != nil {
		return err
	}
	registry, err := buildRegistryWithConfigHome(*configHome)
	if err != nil {
		return err
	}
	defer registry.Close()
	registry.EnableAsyncCursor()
	registry.ConnectCodex(version)
	registry.ConnectMuse()

	// Messages for sessions with no live input channel wait here until their
	// next Stop hook, which is the only moment such a session can be reached.
	pending := source.NewPendingQueue()
	attachPending(registry, pending)

	// Hook receiver: loopback only, and the reason state changes are exact
	// rather than polled.
	hookServer := hook.NewServer(cfg.Token)
	hookServer.SetPendingSource(pending.Take)

	// Reading answers out loud, if it has been switched on. Failures here are
	// logged and otherwise ignored: a speech service being down is not a
	// reason for the agent monitor to stop working.
	if speaker := speech.New(cfg.Speech, slog.New(slog.NewTextHandler(io.Discard, nil))); speaker.Enabled() {
		hookServer.SetSpeaker(speaker.Speak)
		fmt.Printf("%s\n", dim("speech     reading turns aloud in "+cfg.Speech.Voice))
	}
	listener, err := net.Listen("tcp", addr)
	if err != nil {
		return describeListenError(err, addr)
	}
	if cfg.HookAddr != addr {
		cfg.HookAddr = addr
		if err := hook.SaveConfig(*configHome, cfg); err != nil {
			_ = listener.Close()
			return fmt.Errorf("save hook listener address: %w", err)
		}
	}
	// The cross-platform app reaches the daemon over a WebSocket on this
	// listener, as it cannot open am.sock from a web view or from Windows.
	appToken, err := daemon.NewAppToken()
	if err != nil {
		_ = listener.Close()
		return fmt.Errorf("make the app token: %w", err)
	}
	apps := newAppGateway(appToken)
	if dir, dirErr := hook.ConfigDir(*configHome); dirErr == nil {
		apps.web.KeepIn(filepath.Join(dir, daemon.WebSessionsFile))
		apps.webStore = webapp.ForThisBuild(dir, version)
	}
	hookServer.Mount("/app", http.HandlerFunc(apps.protocol))
	hookServer.Mount("/app/terminal", http.HandlerFunc(apps.terminal))
	// The web app, for `am web`: the browser signs in with a one-time code
	// and is then served the app (webapp.go).
	hookServer.Mount("/app/web-ready", http.HandlerFunc(apps.webReady))
	hookServer.Mount("/app/login-code", http.HandlerFunc(apps.loginCode))
	hookServer.Mount("/login", http.HandlerFunc(apps.login))
	hookServer.Mount("/app/host/", http.HandlerFunc(apps.host))
	hookServer.Mount("/app/watch", http.HandlerFunc(apps.watch))
	hookServer.Mount("/__editor/file", http.HandlerFunc(apps.editorFile))
	hookServer.Mount("/", http.HandlerFunc(apps.page))
	hookErrs := make(chan error, 1)
	go func() { hookErrs <- hookServer.Serve(ctx, listener) }()
	fmt.Printf("%s\n", dim("hooks      listening on "+addr))

	console := &printSink{quiet: relayURL != ""}
	sinks := []daemon.Transport{console}

	var client *daemon.Client
	if relayURL != "" {
		client = daemon.NewClient(relayURL, relayToken)
		client.OnStatus = func(connected bool, detail string) {
			if connected {
				fmt.Printf("%s %s\n", stamp(), dim("relay      connected to "+detail))
				return
			}
			fmt.Printf("%s %s\n", stamp(), dim("relay      disconnected ("+detail+") — retrying"))
		}
		relayClient := client
		client.OnPairCode = func(code, token string, expiresAt time.Time) {
			link := PairingURL(relayURL, token)
			if relayClient.Secure != nil {
				macKey, secret := relayClient.Secure.NewPairing(code, token, expiresAt)
				link = SealedPairingURL(link, macKey, secret)
			}
			printPairCode(link, code, expiresAt)
		}
		sinks = append(sinks, client)
		fmt.Printf("%s\n", dim("relay      "+relayURL+"  account "+string(client.Account())))
	} else {
		fmt.Printf("%s\n", dim("relay      disabled — this daemon is not reachable from your phone"))
	}

	// Apps on this Mac, Agentman for Mac first, reach the daemon over a socket
	// in the config directory: no relay in between, and only this user can
	// open it. A second daemon on the same config leaves the socket alone.
	var local *daemon.LocalServer
	if dir, dirErr := hook.ConfigDir(*configHome); dirErr == nil {
		local = daemon.NewLocalServer(filepath.Join(dir, "am.sock"))
		if err := local.Listen(); err != nil {
			fmt.Printf("%s\n", dim("app        "+err.Error()))
			local = nil
		} else {
			sinks = append(sinks, local)
			fmt.Printf("%s\n", dim("app        listening on "+collapseHome(local.Path())))
		}
	}

	// Agents run on a tmux server of their own, started here so it belongs
	// to am serve (and, run by the service, to no terminal at all): quitting
	// a terminal app leaves them running.
	if tmux.Available() {
		if err := tmux.EnsureServer(ctx); err != nil {
			fmt.Printf("%s\n", dim("agents     "+err.Error()))
		} else {
			fmt.Printf("%s\n", dim("agents     tmux server "+collapseHome(tmux.SocketPath())))
		}
	}

	sink := multiSink{sinks: sinks}
	agent := daemon.New(registry, sink)
	// The user's prefs for projects and agents, shared by the Mac app and
	// every phone: each is told when one changes them.
	prefsDir, _ := hook.ConfigDir(*configHome)
	prefs := daemon.NewPrefsStore(prefsDir)
	prefs.OnChange(func(changed protocol.Prefs) {
		_ = sink.Send(protocol.Event{Type: protocol.EvtPrefs, Prefs: &changed})
	})
	// Agents outside the space the user is in keep quiet.
	agent.SetQuiet(prefs.Quiet)
	agent.SetPlace(prefs.Place)
	// A request that takes a while is named in the log, so a daemon that
	// seems stuck can be read rather than restarted blind.
	daemon.Logf = func(format string, args ...any) {
		fmt.Printf("%s %s\n", stamp(), dim(fmt.Sprintf(format, args...)))
	}
	// The user's names for sessions, and the agents they asked to hear from
	// while Agentman speaks for the rest, before the first sweep.
	if dir, dirErr := hook.ConfigDir(*configHome); dirErr == nil {
		agent.SetNamesFile(filepath.Join(dir, "names.json"))
		agent.SetLinksFile(filepath.Join(dir, "links.json"))
		registry.KeepEnded(filepath.Join(dir, "ended.json"))
		agent.SetAlertsFile(filepath.Join(dir, "alerts.json"))
		// Every conversation's words, for search in the apps.
		agent.SetSearchFile(filepath.Join(dir, "search.db"))
		// What every agent spent, hour by hour, for Usage to go by once a
		// conversation is deleted.
		agent.SetUsageHistoryFile(filepath.Join(dir, "usage-history.db"))
		// What Agentman's own Antigravity runs cost, kept as their
		// conversations are deleted. Only the login service deletes those
		// left before: a daemon with a home of its own, or one started in a
		// terminal, is a test's or a second copy's.
		agent.SetKeptUsageFile(filepath.Join(dir, "usage-kept.jsonl"), *configHome == "" && inService())
	}
	// The projects and sessions seen, kept for after a restart, by the one
	// daemon that owns this config's am.sock.
	if dir, dirErr := hook.ConfigDir(*configHome); dirErr == nil && local != nil {
		if saved, openErr := library.Open(filepath.Join(dir, "library.db")); openErr != nil {
			fmt.Printf("%s\n", dim("projects   not saved: "+openErr.Error()))
		} else {
			defer saved.Close()
			agent.SetLibrary(saved, daemon.LibraryHooks{
				// Only the apps on this Mac are told of each change: it is a
				// long list to send a phone that may not show it.
				Changed: func(current protocol.Library) {
					_ = local.Send(protocol.Event{Type: protocol.EvtLibrary, Library: &current})
				},
				Moved: func(from, to string) { _ = prefs.Move(from, to) },
				Hidden: func(project string) bool {
					return prefs.Prefs().Projects[project].Hidden
				},
				// A new project goes in the space the user is in.
				Added: prefs.Place,
			})
		}
	}
	// Language servers for the editor in Agentman for Mac: started on first
	// use, stopped when idle, and all stopped with am serve.
	languages := lsp.NewHost(languageOptions(cfg, *configHome))
	defer languages.Close()
	// The phones and tablets that reach this Mac, for Agentman for Mac's
	// Devices page, which hears of each change.
	devicesPath := ""
	if dir, dirErr := hook.ConfigDir(*configHome); dirErr == nil {
		devicesPath = filepath.Join(dir, "devices.json")
	}
	devices := daemon.NewDevices(devicesPath)
	// Sealing what this Mac and its phones say to each other, so the relay
	// can't read it: this Mac's key, beside the devices.
	var secure *daemon.Secure
	if client != nil && devicesPath != "" {
		if secure, err = daemon.NewSecure(filepath.Dir(devicesPath), devices); err != nil {
			return fmt.Errorf("end-to-end key: %w", err)
		}
		client.Secure = secure
	}
	// What removing a device and resetting pairings reach: notifications,
	// sealing, and each user of the relay identity, added as they are made
	// below.
	relayUsers := &deviceHooks{
		forgetPush:    agent.ForgetPushOf,
		forgetAllPush: agent.ForgetAllPush,
		newIdentity:   func() (string, error) { return hook.NewRelayIdentity(*configHome) },
		secure:        secure,
		relayFixedBy:  relayFixedBy,
		saveRelay:     func(url string) error { return saveRelay(*configHome, url) },
	}
	if local != nil {
		devices.OnChange(func(list []protocol.Device) {
			_ = local.Send(protocol.Event{Type: protocol.EvtDevices, Devices: list})
		})
		requests := deviceRequests(prefsRequests(appRequests(agent.HandleFrom, languages, *configHome, agent.PaneFor), prefs, true), client, devices, relayURL, relayUsers)
		// A device that has just paired: said on this Mac, and on the user's
		// phones.
		devices.OnPaired(func(device protocol.Device) {
			fmt.Printf("%s %s\n", stamp(), dim("devices    a device paired: "+device.Name))
			_ = local.Send(protocol.Event{Type: protocol.EvtDevicePaired, Device: &device})
			agent.AlertDevicePaired(device)
		})
		go func() {
			if err := local.Serve(ctx, requests, agent.DisconnectSubscriber); err != nil {
				fmt.Fprintf(os.Stderr, "am: %v\n", err)
			}
		}()
		// Only the daemon that owns am.sock speaks for this config to apps.
		apps.serve(ctx, local, agent.PaneFor)
		if dir, dirErr := hook.ConfigDir(*configHome); dirErr == nil {
			endpoint := daemon.AppEndpoint{URL: "ws://" + addr + "/app", Terminal: "ws://" + addr + "/app/terminal", Token: appToken}
			if path, err := daemon.WriteAppEndpoint(dir, endpoint); err != nil {
				fmt.Printf("%s\n", dim("app        "+err.Error()))
			} else {
				defer os.Remove(path)
				fmt.Printf("%s\n", dim("app        WebSocket on "+endpoint.URL+" ("+collapseHome(path)+")"))
			}
		}
	}
	if client != nil {
		client.RemovedTokens = devices.RemovedTokens
		client.Refused = devices.Refused
		client.OnDeviceSeen = devices.Seen
		client.OnDeviceDisconnected = func(deviceID string) {
			agent.DisconnectSubscriber(deviceID)
			devices.Left(deviceID)
		}
		// The daemon's own link to the relay ended: its phones may still be
		// there, and come back under the same names once it reconnects.
		client.OnDeviceUnreachable = func(deviceID string) {
			agent.DisconnectSubscriber(deviceID)
			devices.Lost(deviceID)
		}
	}

	// Which agentman this is travels with every session list, and so does
	// what is newer, once GitHub has said. The phone offers the upgrade; this
	// only finds out.
	updates := update.NewChecker(version)
	upgrade := update.UpgradeCommand
	install := installRoute()
	agent.SetDaemonInfo(func() *protocol.DaemonInfo { return daemonInfo(updates, upgrade, install) })
	if cfg.Updates.Enabled() && version != "dev" {
		updates.OnChange = func(status update.Status) {
			if status.Behind > 0 {
				fmt.Printf("%s %s\n", stamp(), dim("update     "+describeBehind(status)+" — "+upgrade))
			}
			agent.AnnounceDaemonInfo()
		}
		go updates.Run(ctx, update.Every)
	}

	// Agentman, the manager agent: one conversation, here in the daemon, that
	// reads every agent for the user. It runs on the user's own Claude API
	// key, set from Agentman for Mac and kept in the Keychain.
	if dir, dirErr := hook.ConfigDir(*configHome); dirErr == nil {
		notes := knowledge.Open(filepath.Join(dir, "knowledge"))
		// The notes marked for every agent go into each agent's own files. A
		// daemon with its own config home is a test one, beside the user's
		// real agents: its empty notes must not take theirs out.
		if homes, err := knowledge.HomesFromEnv(); err == nil && *configHome == "" {
			agent.SetSharedNotes(notes, homes, filepath.Join(dir, "shared-notes.json"))
		}
		boss, err := manager.New(manager.Config{
			Dir:       filepath.Join(dir, "manager"),
			Secrets:   secrets.Default(dir),
			Agents:    managerAgents{daemon: agent},
			Knowledge: notes,
			Emit: func(event protocol.Event) {
				_ = sink.Send(event)
				// Its key set or taken away turns Agentman on or off, which
				// decides who notifies: the apps hear it with the sessions.
				if event.Type == protocol.EvtManagerSettings {
					agent.AnnounceDaemonInfo()
				}
			},
			News: agent.AlertAgentman,
		})
		if err != nil {
			fmt.Printf("%s\n", dim("agentman   "+err.Error()))
		} else {
			agent.SetManager(boss)
			go boss.Run(ctx)
			state := "ready"
			if settings := boss.Handle(ctx, protocol.Request{Type: protocol.ReqManagerSettings}); settings.ManagerSettings == nil || !settings.ManagerSettings.KeySet {
				state = "waiting for an API key (set it in Agentman for Mac)"
			} else {
				// Agents get Agentman's tools out of the box once it is set up.
				go giveAgentsTools(cfg)
			}
			fmt.Printf("%s\n", dim("agentman   "+state))
		}
	}

	// Servers agents start are found either way; sharing one as a preview
	// link needs the relay.
	var sharer daemon.ServerSharer
	var relaySharer *servers.Sharer
	if relayURL != "" {
		relaySharer = servers.NewSharer(relayURL, relayToken)
		sharer = relaySharer
	}
	if relaySharer != nil {
		relayUsers.switchTo = append(relayUsers.switchTo, relaySharer.SetToken)
	}
	watcher := servers.NewWatcher()
	ignoreHookPort(watcher)
	agent.SetServers(watcher, sharer)

	var images *attachments.Store
	// Images sent with a message are written here: a phone's arrive through
	// the relay, the Mac app's with the message itself, so a daemon without a
	// relay still keeps the Mac's.
	{
		if dir, dirErr := hook.ConfigDir(*configHome); dirErr == nil {
			store := attachments.New(dir, relayURL, relayToken)
			images = store
			relayUsers.switchTo = append(relayUsers.switchTo, images.SetToken)
			agent.SetAttachments(store)
			// At startup as well as on the hour: leave the daemon off for a
			// fortnight and it should tidy up when it returns rather than wait.
			if err := store.Sweep(time.Now()); err != nil {
				fmt.Printf("%s\n", dim("images     could not tidy old images: "+err.Error()))
			}
			go func() {
				ticker := time.NewTicker(time.Hour)
				defer ticker.Stop()
				for {
					select {
					case <-ctx.Done():
						return
					case now := <-ticker.C:
						_ = store.Sweep(now)
					}
				}
			}()
		}
	}

	// Push is what covers the gap a live socket cannot: once iOS suspends the
	// app there is no websocket to deliver on, which is exactly when the user
	// has walked away and most wants to be told.
	if dir, dirErr := hook.ConfigDir(*configHome); dirErr == nil {
		store := push.NewStore(dir)
		agent.SetPush(push.NewSender(store, cfg.Push))
		if devices := len(store.Tokens()); devices > 0 {
			fmt.Printf("push       %d device(s) registered\n", devices)
		}
	}

	// Record hook activity for `am doctor`, then pass it to the daemon.
	hookEvents := make(chan hook.Event, 32)
	go func() {
		defer close(hookEvents)
		for {
			select {
			case <-ctx.Done():
				return
			case event := <-hookServer.Events():
				if err := store.RecordFired(event.Kind, time.UnixMilli(event.ReceivedAt)); err != nil {
					fmt.Fprintf(os.Stderr, "am: warning: %v\n", err)
				}
				select {
				case hookEvents <- event:
				default: // never block a hook delivery; the agent is waiting
				}
			}
		}
	}()

	if client != nil {
		go func() { _ = client.Run(ctx, namingDevices(prefsRequests(agent.HandleFrom, prefs, false), devices)) }()
	}

	fmt.Printf("%s\n\n", dim("ctrl-c to stop"))

	daemonDone := make(chan error, 1)
	go func() { daemonDone <- agent.Run(ctx, hookEvents) }()
	registry.ResumeQueued()

	select {
	case <-ctx.Done():
		return nil
	case err := <-hookErrs:
		return err
	case err := <-daemonDone:
		return err
	}
}

// describeListenError turns a bind failure into something actionable.
//
// "address already in use" is technically accurate and practically useless:
// the cause is almost always a second `am serve` the user forgot about, and
// the raw error says nothing about that or about how to run two on purpose.
func describeListenError(err error, addr string) error {
	if err == nil {
		return nil
	}
	if errors.Is(err, syscall.EADDRINUSE) {
		return fmt.Errorf(
			"another agentman daemon is already listening on %s.\n"+
				"       Stop it first, or run this one on a different port:\n"+
				"         am serve -addr 127.0.0.1:8788", addr)
	}
	return err
}

// runPair prints a pairing code for the phone.
//
// The code is minted by the relay and lives only in its memory for sixty
// seconds, so pairing needs no account, no email, and no stored record.
//
// This uses plain HTTP rather than the daemon's websocket: opening a second
// daemon socket would replace the live one (newest wins per account) and knock
// the running daemon offline every time the user paired a device.
func runPair(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("pair", flag.ExitOnError)
	relayFlag := fs.String("relay", "", relayFlagHelp)
	configHome := fs.String("config-home", "", "separate home for Agentman daemon state")
	if err := fs.Parse(args); err != nil {
		return err
	}
	relayURL, _ := chooseRelay(*relayFlag, savedRelay(*configHome))
	if relayURL == "" {
		return fmt.Errorf("pairing needs a relay, but it was disabled with -relay none")
	}
	relayURL, err := normalizeRelayURL(relayURL)
	if err != nil {
		return err
	}

	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()

	// The running daemon makes the code: it keeps the secret the QR code
	// carries, which a phone proves it saw when it first seals.
	dir, err := hook.ConfigDir(*configHome)
	if err != nil {
		return err
	}
	socket := filepath.Join(dir, "am.sock")
	if path := os.Getenv("AGENTMAN_SOCKET"); path != "" && *configHome == "" {
		socket = path
	}
	event, err := socketCall(socket)(ctx, protocol.Request{Type: protocol.ReqPairCode})
	if err != nil {
		return fmt.Errorf("agentman isn't running on this Mac, and a phone pairs with it: start it with am setup, then run am pair again")
	}
	if event.Type != protocol.EvtPairCode || event.PairCode == nil {
		if event.Error != "" {
			return errors.New(event.Error)
		}
		return fmt.Errorf("agentman couldn't make a code")
	}
	_ = relayURL
	printPairCode(event.PairCode.URL, event.PairCode.Code, time.UnixMilli(event.PairCode.ExpiresAt))
	return nil
}

type pairCodeResponse struct {
	Code      string `json:"code"`
	Token     string `json:"token"`
	ExpiresAt int64  `json:"expiresAt"`
}

func readPairCodeResponse(reader io.Reader, now time.Time) (pairCodeResponse, error) {
	var body pairCodeResponse
	raw, err := io.ReadAll(io.LimitReader(reader, maxPairCodeResponse+1))
	if err != nil {
		return body, fmt.Errorf("read pairing response: %w", err)
	}
	if len(raw) > maxPairCodeResponse {
		return body, fmt.Errorf("relay pairing response exceeds %d bytes", maxPairCodeResponse)
	}
	if err := json.Unmarshal(raw, &body); err != nil {
		return body, fmt.Errorf("relay returned invalid pairing JSON: %w", err)
	}
	if len(body.Code) != 10 || !allDigits(body.Code) {
		return body, fmt.Errorf("relay returned an invalid pairing code")
	}
	if !relay.IsPairingToken(body.Token) {
		return body, fmt.Errorf("relay returned an invalid pairing token")
	}
	expires := time.UnixMilli(body.ExpiresAt)
	if !expires.After(now.Add(-5*time.Second)) || expires.After(now.Add(5*time.Minute)) {
		return body, fmt.Errorf("relay returned an invalid pairing expiry")
	}
	return body, nil
}

func allDigits(value string) bool {
	for _, character := range value {
		if character < '0' || character > '9' {
			return false
		}
	}
	return true
}

// PairingURL is the payload encoded in the QR code.
//
// A URL rather than bare JSON so the same string works as a deep link: tapping
// it on the phone opens the app straight into pairing, which is the whole
// point for anyone reading this over a remote shell where scanning is not an
// option.
//
// The relay is omitted when it is the default one, because payload length
// drives the QR version and so the printed size — dropping those sixty-odd
// characters takes the code from twenty rows to sixteen. A custom relay is
// still spelled out in full: a self-hoster whose QR quietly pointed at the
// public relay would be a far worse outcome than a slightly taller square.
func PairingURL(relayURL, token string) string {
	relay := strings.TrimRight(relayURL, "/")
	if sameRelay(relay, DefaultRelay) {
		return "agentman://pair?token=" + url.QueryEscape(token)
	}
	return fmt.Sprintf("agentman://pair?relay=%s&token=%s",
		url.QueryEscape(relay), url.QueryEscape(token))
}

// SealedPairingURL adds this Mac's public key and a one-time secret to a
// pairing link. The relay never sees either: a phone that scans the code
// learns the key it will seal with, and proves to this Mac it saw the code.
func SealedPairingURL(link, macKey, secret string) string {
	return link + "&k=" + url.QueryEscape(macKey) + "&s=" + url.QueryEscape(secret)
}

func printPairCode(link, code string, expiresAt time.Time) {
	remaining := time.Until(expiresAt).Round(time.Second)
	if remaining < 0 {
		remaining = 0
	}

	// The QR carries the long token, so scanning needs no typing and no relay
	// address — and because that secret is 128 bits, it is not something worth
	// guessing, unlike the ten digits below it.
	if link != "" && isTerminal() {
		fmt.Println()
		// Half blocks pack two QR rows into one terminal line, which is most of
		// why this fits on screen alongside the prompt that printed it.
		//
		// This is as dense as a terminal QR can honestly get. A cell is about
		// half as wide as it is tall, so one module across by two down comes
		// out square, which is what scanners expect. Packing 2x2 modules into
		// a cell would halve the width again but leave every module squashed
		// to a 1:2 rectangle, and a code that is smaller but does not scan is
		// not smaller.
		//
		// The quiet zone stays for the same reason: it is the margin a scanner
		// uses to find the code at all, and measuring showed removing it saves
		// nothing anyway.
		qrterminal.GenerateWithConfig(link, qrterminal.Config{
			// Level L, not M. Error correction exists to survive physical
			// damage — smudges, tears, dirt on a printed label. A code drawn
			// on a screen and scanned seconds later has none of that, and the
			// lower level drops this payload from a 33-module code to 29,
			// which is two fewer rows and four fewer columns.
			Level:          qr.L,
			Writer:         os.Stdout,
			HalfBlocks:     true,
			BlackChar:      qrterminal.BLACK_BLACK,
			WhiteChar:      qrterminal.WHITE_WHITE,
			BlackWhiteChar: qrterminal.BLACK_WHITE,
			WhiteBlackChar: qrterminal.WHITE_BLACK,
			QuietZone:      1,
		})
	}

	if parsed, err := url.Parse(link); err == nil && parsed.Query().Get("relay") != "" {
		fmt.Printf("\n  %s\n\n", dim(link))
		fmt.Printf("  %s\n", dim(fmt.Sprintf(
			"scan the code above or open the link — typing digits only works on Agentman's relay, for %s", remaining)))
		return
	}

	fmt.Printf("\n  %s\n\n", bold(spaced(relay.FormatPairingCode(code))))
	fmt.Printf("  %s\n", dim(fmt.Sprintf(
		"scan the code above, or type these digits — either works, for %s", remaining)))
}

// spaced widens a code so it can be read off a screen at a glance, keeping
// the grouping it arrives with.
func spaced(code string) string {
	var out []string
	for _, group := range strings.Fields(code) {
		out = append(out, strings.Join(strings.Split(group, ""), " "))
	}
	return strings.Join(out, "   ")
}

// serviceShellEnv is the login shell's environment for the service. On a Mac
// the shell isn't run at every login: see shellenv.Cache.
func serviceShellEnv(ctx context.Context, configHome string) (env []string, fresh bool, err error) {
	dir, dirErr := hook.ConfigDir(configHome)
	home, homeErr := os.UserHomeDir()
	if runtime.GOOS != "darwin" || dirErr != nil || homeErr != nil {
		env, err = shellenv.Load(ctx)
		return env, true, err
	}
	return shellenv.Cache{
		Path: filepath.Join(dir, "shell-env"), Keys: secrets.Default(dir), Home: home,
		Now: time.Now, Load: shellenv.Load,
	}.Environment(ctx)
}
