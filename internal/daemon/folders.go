package daemon

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

// maxFolderPathBytes bounds a directory the phone names.
//
// The same ceiling validateLaunchPath uses. Unlike a launch path this one may
// be absolute, because the folder filter has to reach directories the browser
// cannot — a dot-directory, a checkout outside the Mac user's home — but it is
// still only ever compared against what the index already found.
const maxFolderPathBytes = 4096

// recentFolderLimit is how many folders the Recent list carries.
//
// It is a shortcut list, not an archive: the browser is there for the rest.
const recentFolderLimit = 12

// validateFolderPath checks a directory named for reading history.
//
// Deliberately looser than validateLaunchPath, which guards a path the daemon
// is about to *spawn a process in*. Nothing is executed here and the path is
// never opened: it is matched against working directories already recorded in
// the agents' own stores, so an absolute path and a dot-directory are both
// legitimate — that is where a good deal of the history lives.
func validateFolderPath(raw string) error {
	if raw == "" {
		return errors.New("daemon: a folder is required")
	}
	if len(raw) > maxFolderPathBytes || strings.ContainsAny(raw, "\\\x00") {
		return errors.New("daemon: invalid folder")
	}
	return nil
}

// folderDirectory resolves what the phone named to an absolute directory.
//
// The browser walks relative to the Mac user's home, exactly as the New
// session browser does, while Recent hands back the absolute path it was
// given. Both arrive here.
func folderDirectory(raw string) (string, error) {
	if err := validateFolderPath(raw); err != nil {
		return "", err
	}
	if filepath.IsAbs(raw) {
		return filepath.Clean(raw), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Clean(filepath.Join(home, raw)), nil
}

// listFolders answers ReqListFolders with the directories agents ran in.
func (d *Daemon) listFolders(ctx context.Context) ([]protocol.Folder, error) {
	index, err := d.registry.Folders(ctx)
	if index == nil {
		return nil, err
	}
	// A partial index is still worth showing: one agent's store being
	// unreadable should not blank the folders of the other five.
	return index.Recent(recentFolderLimit), nil
}

// annotateDirectories attaches an agent count to each browsable child.
//
// Counts are for the whole subtree, so the number beside "Desktop" is the
// number selecting it would show. A child with no agents is left out rather
// than sent as a zero, which keeps the common case — a home directory of
// folders no agent has touched — from paying for a field per row.
func (d *Daemon) annotateDirectories(ctx context.Context, parent string, names []string) []protocol.Folder {
	index, _ := d.registry.Folders(ctx)
	if index == nil || len(names) == 0 {
		return nil
	}
	base, err := folderDirectory(parent)
	if err != nil {
		return nil
	}
	folders := make([]protocol.Folder, 0, len(names))
	for _, name := range names {
		folder := index.Under(filepath.Join(base, name))
		if folder.Agents == 0 {
			continue
		}
		// The phone joins this onto the path it is browsing, so it travels as
		// the child's name rather than as an absolute path it did not ask for.
		folder.Path = name
		folders = append(folders, folder)
	}
	return folders
}

// directorySessions answers ReqDirectorySessions, with the absolute directory
// it read. A folder chosen by browsing is named relative to home, which the
// phone does not know, and it needs the absolute path to match sessions that
// start there later.
func (d *Daemon) directorySessions(ctx context.Context, raw string) ([]protocol.Session, string, error) {
	dir, err := folderDirectory(raw)
	if err != nil {
		return nil, "", err
	}
	sessions, err := d.registry.InDirectory(ctx, dir, source.DefaultPastLimit)
	if sessions == nil && err != nil {
		return nil, "", err
	}
	// One folder by other names. A project is named by its real path (one
	// project however it was reached), the agents in it by the path each
	// was started in: /var for /private/var, a link to the code folder.
	// What ran there under those names ran in the project too.
	if others := d.otherSpellings(dir); len(others) > 0 {
		seen := make(map[string]bool, len(sessions))
		for _, session := range sessions {
			seen[session.ID] = true
		}
		for _, other := range others {
			more, _ := d.registry.InDirectory(ctx, other, source.DefaultPastLimit)
			for _, session := range more {
				if !seen[session.ID] {
					seen[session.ID] = true
					sessions = append(sessions, session)
				}
			}
		}
		source.SortSessions(sessions)
		if len(sessions) > source.DefaultPastLimit {
			sessions = sessions[:source.DefaultPastLimit]
		}
	}
	// Held to the same bounds as the board: the app refuses a whole list
	// over one session's out-of-range field.
	d.mu.Lock()
	names := d.names
	links := d.links
	d.mu.Unlock()
	for i := range sessions {
		sessions[i] = names.apply(sessions[i])
		sessions[i] = links.apply(sessions[i])
		normalizeSessionStatus(&sessions[i])
	}
	return sessions, dir, nil
}

// otherSpellings is a project's folder as its live agents write it, where
// that differs: each agent's own path, up to the part it shares with the
// project. Only for a folder that is a live agent's project, so nothing the
// phone names is looked up on disk.
func (d *Daemon) otherSpellings(dir string) []string {
	seen := map[string]bool{dir: true}
	var out []string
	for _, session := range d.snapshot() {
		if session.Project != dir {
			continue
		}
		if spelled := spelledAs(dir, session.Cwd); spelled != "" && !seen[spelled] {
			seen[spelled] = true
			out = append(out, spelled)
		}
	}
	return out
}

// spelledAs is folder written the way cwd writes the part they share: from
// the nearest folder over cwd that is, on disk, folder or a folder over it.
// "" when they share none (the root alone is nothing shared).
func spelledAs(folder, cwd string) string {
	real, err := filepath.EvalSymlinks(folder)
	if err != nil {
		return ""
	}
	for dir := filepath.Clean(cwd); ; {
		parent := filepath.Dir(dir)
		if parent == dir {
			return ""
		}
		if r, err := filepath.EvalSymlinks(dir); err == nil && (r == real || strings.HasPrefix(real, r+string(filepath.Separator))) {
			return filepath.Join(dir, strings.TrimPrefix(real, r))
		}
		dir = parent
	}
}
