package main

import (
	"bytes"
	"context"
	"flag"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"time"

	"github.com/lenajeremy/agentman/internal/hook"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
	"github.com/lenajeremy/agentman/internal/tmux"
	"github.com/lenajeremy/agentman/internal/update"
)

// runHook is the handler the agent CLIs invoke: `am hook <kind> <event>`.
//
// It runs inside the agent's critical path — the session is blocked until this
// returns — so it is deliberately spartan: read stdin, POST it, exit. It also
// exits 0 unconditionally. A daemon that is not running, a wedged socket, or a
// malformed payload must never surface as a hook failure in someone's coding
// session; missing a status update is always the cheaper outcome.
func runHook(ctx context.Context, args []string) error {
	if os.Getenv("AGENTMAN_INTERNAL") == "1" {
		return nil
	}
	if len(args) < 2 {
		return nil
	}
	kind, event := args[0], args[1]
	answered := false
	if kind == string(protocol.KindCursorCLI) {
		// Cursor counts a hook that prints nothing as a failed one. "{}" is
		// "carry on"; a queued message from the daemon replaces it.
		defer func() {
			if !answered {
				_, _ = os.Stdout.Write([]byte("{}\n"))
			}
		}()
	}

	var payload []byte
	// Claude writes its hook payload to stdin. Codex's supported `notify`
	// command instead appends one JSON argument to the configured argv.
	if kind == string(protocol.KindCodex) && len(args) >= 3 {
		payload = []byte(args[len(args)-1])
	} else {
		var err error
		payload, err = io.ReadAll(io.LimitReader(os.Stdin, 1<<20))
		if err != nil {
			return nil
		}
	}

	cfg, err := hook.LoadConfig("")
	if err != nil {
		return nil
	}

	// Short and hard: the user is waiting on this.
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()

	url := fmt.Sprintf("http://%s/hook/%s/%s", cfg.ListenAddr(), kind, event)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(payload))
	if err != nil {
		return nil
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Agentman-Token", cfg.Token)

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil // daemon not running; that is fine and expected
	}
	defer resp.Body.Close()

	// The daemon answers a Stop hook with a decision when the user has a
	// message waiting. Relaying it on stdout is what actually delivers that
	// message into a session with no live input channel.
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil || len(bytes.TrimSpace(body)) == 0 {
		return nil
	}
	// Kiro adds what a session-start or prompt hook prints to the model's
	// context, and a stop hook cannot continue a turn: a Kiro hook prints
	// nothing, whatever the daemon says.
	if kind == string(protocol.KindKiro) {
		return nil
	}
	if resp.StatusCode == http.StatusOK {
		_, _ = os.Stdout.Write(body)
		answered = true
	}
	return nil
}

// stableBinaryPath returns the path to record in an agent's hook config.
//
// It deliberately does not resolve symlinks. Homebrew installs `am` at
// /opt/homebrew/bin/am, a symlink into a version-pinned Caskroom directory
// that the next upgrade deletes; writing the resolved path produces a hook
// command that stops existing the moment agentman updates. That is not
// hypothetical — hooks installed at 0.6.0 kept pointing into
// Caskroom/agentman/0.6.0 and every Claude hook failed with ENOENT after an
// upgrade, so sessions silently stopped reporting. The symlink is what the
// package manager keeps pointing at the current version, so it is the stable
// thing to name. Only a path that does not resolve at all falls back.
func stableBinaryPath(path string) string {
	if path == "" {
		return path
	}
	if _, err := os.Stat(path); err == nil {
		return path
	}
	if resolved, err := filepath.EvalSymlinks(path); err == nil {
		return resolved
	}
	return path
}

// mustExecutable reports our own path, empty when it cannot be determined.
func mustExecutable() string {
	binary, err := os.Executable()
	if err != nil {
		return ""
	}
	return binary
}

// managedBinary is the copy Agentman for Mac runs the daemon from,
// ~/.agentman/bin/am, when the app has put one there.
func managedBinary() (string, bool) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", false
	}
	path := update.ManagedPath(home)
	return path, update.IsManaged(path)
}

// hookBinary is the am an agent's hooks call. Where Agentman for Mac
// manages the daemon, that is its copy, whichever am installs the hooks:
// the path never changes when the app is moved or updated, or when
// Homebrew's am comes and goes, and it is the am the daemon runs. Otherwise
// it is this am, named as stableBinaryPath says, as it always was.
func hookBinary() (string, error) {
	if managed, ok := managedBinary(); ok {
		return managed, nil
	}
	binary, err := os.Executable()
	if err != nil {
		return "", fmt.Errorf("cannot determine own path: %w", err)
	}
	return stableBinaryPath(binary), nil
}

// runInstallHooks registers agentman's hooks with every supported agent.
func runInstallHooks(ctx context.Context, args []string, remove bool) error {
	fs := flag.NewFlagSet("install-hooks", flag.ExitOnError)
	dryRun := fs.Bool("dry-run", false, "show what would change without writing")
	kiro := fs.Bool("kiro", false, "only Kiro's opt-in agent, ~/.kiro/agents/agentman.json")
	if err := fs.Parse(args); err != nil {
		return err
	}

	binary, err := hookBinary()
	if err != nil {
		return err
	}

	cfg, err := hook.LoadConfig("")
	if err != nil {
		return err
	}

	installer := hook.Installer{Binary: binary}
	var plans []hook.Plan
	switch {
	case *kiro:
		// Opt-in, and never part of the default set: Kiro takes hooks only
		// from an agent of Agentman's own (see internal/hook/install_kiro.go).
		plans = []hook.Plan{installer.PlanKiro(remove, func() (map[string]any, error) {
			return hook.KiroDefaultAgent(ctx)
		})}
	default:
		plans, err = installer.Plans(cfg.Token, remove)
		if err != nil {
			return err
		}
		// Uninstalling takes out everything Agentman installed, the opt-in
		// Kiro agent included.
		if home, err := os.UserHomeDir(); remove && err == nil && hook.KiroAgentInstalled(home) {
			plans = append(plans, installer.PlanKiro(true, nil))
		}
	}

	verb, verbPast := "install", "installed"
	if remove {
		verb, verbPast = "remove", "removed"
	}

	var failures int
	for _, plan := range plans {
		switch {
		case plan.Err != nil:
			failures++
			fmt.Printf("  ✗ %-8s %s\n", plan.Kind, plan.Err)
			continue
		case !plan.Changed:
			fmt.Printf("  ✓ %-8s already up to date %s\n", plan.Kind, dim(collapseHome(plan.Path)))
		case *dryRun:
			fmt.Printf("  · %-8s would %s hooks in %s\n", plan.Kind, verb, collapseHome(plan.Path))
		default:
			if err := plan.Apply(); err != nil {
				failures++
				fmt.Printf("  ✗ %-8s %v\n", plan.Kind, err)
				continue
			}
			fmt.Printf("  ✓ %-8s %s hooks in %s\n", plan.Kind, verbPast, collapseHome(plan.Path))
			if plan.Before != "" {
				fmt.Printf("    %s\n", dim("backup: "+collapseHome(plan.Path)+".agentman.bak"))
			}
		}
		if plan.Note != "" && !remove {
			fmt.Printf("    %s\n", dim("note: "+plan.Note))
		}
	}

	// Agentman's tools for agents (am mcp) go in and out with the hooks.
	if !*kiro {
		if mcpBinary, err := toolsBinary(); err == nil {
			if mcpPlans, err := (hook.Installer{Binary: mcpBinary}).MCPPlans(remove); err == nil && len(mcpPlans) > 0 {
				fmt.Printf("\n%s\n", dim("Agentman's tools for agents (am mcp)"))
				failures += applyMCPPlans(mcpPlans, remove, *dryRun)
			}
		}
		if !*dryRun {
			if err := rememberAgentTools(!remove); err != nil {
				return err
			}
		}
	}

	if failures > 0 {
		return fmt.Errorf("%d agent(s) could not be configured", failures)
	}
	if *dryRun {
		fmt.Printf("\n%s\n", dim("dry run — nothing was written"))
		return nil
	}
	if !remove {
		fmt.Printf("\n%s\n", dim("run `am serve` to start receiving events, then `am doctor` to verify"))
	}
	return nil
}

// shortSessionID trims a composite id to something readable in a log line.
func shortSessionID(id string) string {
	if len(id) > 20 {
		return id[:20] + "…"
	}
	return id
}

/* --------------------------------- doctor -------------------------------- */

// runDoctor checks that the pieces agentman depends on are actually present
// and working — including the assumptions about undocumented file formats,
// which is where this project is most exposed to a CLI upgrade.
func runDoctor(ctx context.Context, args []string) error {
	fs := flag.NewFlagSet("doctor", flag.ExitOnError)
	if err := fs.Parse(args); err != nil {
		return err
	}

	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}

	var problems int
	check := func(ok bool, label, detail string) {
		mark := "✓"
		if !ok {
			mark = "✗"
			problems++
		}
		fmt.Printf("  %s %-22s %s\n", mark, label, dim(detail))
	}
	warn := func(label, detail string) {
		fmt.Printf("  %s %-22s %s\n", "⚠", label, dim(detail))
	}

	fmt.Println("Agents")
	registry, err := buildRegistry()
	if err != nil {
		return err
	}
	sessions, discoverErr := registry.Discover(ctx)
	if discoverErr != nil {
		warn("discovery", discoverErr.Error())
	}
	check(true, "sessions found", fmt.Sprintf("%d running", len(sessions)))
	// Agents outlive terminals only on their own tmux server, run by am serve
	// as a login service.
	if runtime.GOOS == "darwin" {
		if serviceLoaded() {
			check(true, "background service", "am serve starts at login; agents outlive terminals")
		} else {
			warn("background service", "not installed: quitting a terminal app can end agents (am service install)")
		}
	}
	if pid := tmux.ServerPID(ctx); pid > 0 {
		check(true, "agents' tmux server", fmt.Sprintf("%s (pid %d)", collapseHome(tmux.SocketPath()), pid))
	}

	fmt.Println("\nHooks")
	cfg, err := hook.LoadConfig("")
	if err != nil {
		return err
	}
	check(cfg.Token != "", "local config", collapseHome(filepath.Join(home, ".agentman", "config.json")))

	binary, _ := hookBinary()
	plans, err := hook.Installer{Binary: binary}.Plans(cfg.Token, false)
	if err != nil {
		return err
	}
	for _, plan := range plans {
		switch {
		case plan.Err != nil:
			check(false, string(plan.Kind)+" hooks", plan.Err.Error())
		case plan.Changed:
			check(false, string(plan.Kind)+" hooks", "not installed — run `am install-hooks`")
		default:
			check(true, string(plan.Kind)+" hooks", "registered in "+collapseHome(plan.Path))
		}
	}
	// Kiro's hooks are opt-in, so their absence is not a problem to report.
	if hook.KiroAgentInstalled(home) {
		check(true, "kiro hooks", "opt-in agent in "+collapseHome(hook.KiroAgentPath(home)))
	}
	// Agentman's tools are for Agentman's users, so a missing one is a
	// suggestion, not a problem.
	if mcpBinary, err := toolsBinary(); err == nil {
		mcpPlans, _ := hook.Installer{Binary: mcpBinary}.MCPPlans(false)
		for _, plan := range mcpPlans {
			label := string(plan.Kind) + " tools"
			switch {
			case plan.Err != nil:
				warn(label, plan.Err.Error())
			case !plan.Changed:
				check(true, label, "am mcp in "+collapseHome(plan.Path))
			case plan.MCPRegistered():
				warn(label, "am mcp from another am — `am mcp install` points it here")
			default:
				warn(label, "Agentman's tools not given — run `am mcp install`")
			}
		}
	}

	// Registered is not the same as working. A syntactically valid config can
	// still point at an old binary or fail at runtime, so report actual recent
	// deliveries separately.
	store, err := hook.NewStore("")
	if err != nil {
		return err
	}
	state := store.Load()
	for _, kind := range registry.Kinds() {
		// OpenCode has no hook system and needs none: its HTTP API reports
		// session state directly. Reporting absent hooks as a warning sent
		// people looking for a problem that does not exist.
		if kind == protocol.KindOpenCode || kind == protocol.KindCursor {
			detail := "via HTTP API — no hooks needed"
			if kind == protocol.KindCursor {
				detail = "via IDE transcript and composer index — no hooks needed"
			}
			check(true, string(kind)+" events", detail)
			continue
		}
		if at, ok := state.LastFired[kind]; ok && at > 0 {
			check(true, string(kind)+" hooks firing", "last fired "+humanAge(at))
		} else {
			warn(string(kind)+" hooks firing", "never observed — turn completion falls back to polling")
		}
	}

	if !anyOpenCode(sessions) {
		oc := source.NewOpenCodeSource(os.Getenv("AGENTMAN_OPENCODE_URL"))
		if oc.Available(ctx) {
			check(true, "opencode server", "reachable, no sessions yet")
		} else {
			// `am opencode` rather than `opencode serve`: serve is headless, so
			// it would leave the user with a reachable API and nowhere to type.
			warn("opencode server", "not running — start a session with `am opencode`")
		}
	}

	fmt.Println("\nDaemon")
	listenAddr := cfg.ListenAddr()
	if err := pingDaemon(ctx, listenAddr); err != nil {
		warn("hook listener", "not running — start it with `am serve`")
	} else {
		check(true, "hook listener", "responding on "+listenAddr)
	}
	// Where Agentman for Mac manages the daemon, say so; for anyone else
	// this section reads as it always did.
	if managed, ok := managedBinary(); ok {
		detail := collapseHome(managed) + ", the copy " + update.ManagingApp + " manages"
		if marker, _ := update.ReadMarker(managed); marker.AppVersion != "" {
			detail += " (installed by " + marker.AppVersion + ")"
		}
		check(true, "daemon's am", detail)
	}
	// Being behind is worth knowing, not a fault: the old version still works.
	switch {
	case version == "dev":
		check(true, "version", "dev build, not compared with releases")
	case !cfg.Updates.Enabled():
		check(true, "version", version+", update checks are off")
	default:
		status, err := update.Check(ctx, &http.Client{Timeout: 10 * time.Second}, update.ReleasesURL, version)
		switch {
		case err != nil:
			warn("version", version+", could not check for a newer one: "+err.Error())
		case status.Behind > 0:
			warn("version", describeBehind(status)+" — "+update.UpgradeCommand)
		default:
			check(true, "version", version+", the latest")
		}
	}

	fmt.Println("\nTranscript formats")
	reportFormatDrift(ctx, registry, sessions, check, warn)

	if problems > 0 {
		fmt.Printf("\n%d problem(s) found.\n", problems)
		return fmt.Errorf("doctor found %d problem(s)", problems)
	}
	fmt.Printf("\n%s\n", "All good.")
	return nil
}

func anyOpenCode(sessions []protocol.Session) bool {
	for _, s := range sessions {
		if s.Kind == protocol.KindOpenCode {
			return true
		}
	}
	return false
}

func pingDaemon(ctx context.Context, addr string) error {
	ctx, cancel := context.WithTimeout(ctx, time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet,
		"http://"+addr+"/health", nil)
	if err != nil {
		return err
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return err
	}
	_ = resp.Body.Close()
	return nil
}

// reportFormatDrift reads a live session through the real parser and reports
// whether anything came back.
//
// The transcript layouts are undocumented, so a CLI upgrade could quietly
// start producing records we skip. Without this check that shows up as an
// inexplicably empty feed on the phone; with it, it is a line in `am doctor`.
func reportFormatDrift(
	ctx context.Context,
	registry interface {
		Page(context.Context, string, string, int) (protocol.Page, error)
	},
	sessions []protocol.Session,
	check func(bool, string, string),
	warn func(string, string),
) {
	if len(sessions) == 0 {
		warn("parser check", "no running sessions to sample")
		return
	}
	type failedSample struct {
		name string
		err  error
	}
	order := make([]protocol.Kind, 0, 3)
	seen := map[protocol.Kind]bool{}
	healthy := map[protocol.Kind]bool{}
	failed := map[protocol.Kind]failedSample{}
	for _, session := range sessions {
		if !seen[session.Kind] {
			seen[session.Kind] = true
			order = append(order, session.Kind)
		}
		if healthy[session.Kind] {
			continue
		}
		page, err := registry.Page(ctx, session.ID, "", 25)
		if err != nil {
			failed[session.Kind] = failedSample{name: session.Name, err: err}
			continue
		}
		if len(page.Messages) == 0 {
			failed[session.Kind] = failedSample{name: session.Name}
			continue
		}
		healthy[session.Kind] = true
		check(true, string(session.Kind)+" transcript",
			fmt.Sprintf("parsed %d messages from %s", len(page.Messages), session.Name))
	}
	for _, kind := range order {
		if healthy[kind] {
			continue
		}
		sample := failed[kind]
		if sample.err != nil {
			check(false, string(kind)+" transcript", sample.err.Error())
			continue
		}
		warn(string(kind)+" transcript",
			"parsed 0 messages from "+sample.name+" — possible format change")
	}
}
