package protocol

// What the user sets for their projects and agents — a project's name and
// picture, the projects hidden, the agents pinned and archived — kept by the
// daemon, so the Mac and every phone show the same. Any of them may change
// it; every app is sent the new prefs (EvtPrefs) when one does.

const (
	// ReqPrefs asks for the prefs, answered with an EvtPrefs, which is also
	// sent to every app whenever they change.
	ReqPrefs RequestType = "prefs"
	EvtPrefs EventType   = "prefs"
	// ReqChangePrefs makes one change, in Change, answered with an EvtPrefs.
	ReqChangePrefs RequestType = "change_prefs"
	// ReqProjectPicture asks for Change.Project's picture, answered with an
	// EvtProjectPicture.
	ReqProjectPicture RequestType = "project_picture"
	EvtProjectPicture EventType   = "project_picture"
	// ReqSeedPrefs brings the Mac app's own prefs, from before the daemon
	// kept them, over once: what the daemon already has wins. Answered with
	// an EvtPrefs.
	ReqSeedPrefs RequestType = "seed_prefs"
)

// Prefs are the user's choices for projects and agents.
type Prefs struct {
	// Projects by project: its main checkout's folder (Session.Project), as
	// the Mac's sidebar keys them.
	Projects map[string]ProjectPref `json:"projects,omitempty"`
	// Pinned agents by session id, in the order pinned.
	Pinned []string `json:"pinned,omitempty"`
	// Archived and Unarchived are when an agent was archived, or brought
	// back, by hand, in milliseconds: archived holds until it works or asks
	// again; brought back holds until it next goes quiet for long.
	Archived   map[string]int64 `json:"archived,omitempty"`
	Unarchived map[string]int64 `json:"unarchived,omitempty"`
	// Seen is how far along each agent was, its LastActivityAt in
	// milliseconds, when the user last looked at it on any of their apps:
	// one that has finished something since is news. Kept for the newest
	// agents only.
	Seen map[string]int64 `json:"seen,omitempty"`
	// Seeded is true once the Mac app's own prefs were brought over.
	Seeded bool `json:"seeded,omitempty"`
}

// ProjectPref is what the user set for one project.
type ProjectPref struct {
	// Name is the user's own name for it; empty is its folder's.
	Name string `json:"name,omitempty"`
	// Picture names its picture, and changes when it is replaced, so an
	// app knows to fetch it again; empty is none.
	Picture string `json:"picture,omitempty"`
	Hidden  bool   `json:"hidden,omitempty"`
}

// PrefsChange is one change to the prefs.
type PrefsChange struct {
	// Project is the project changed: its name (Name, "" for the folder's),
	// whether it is hidden (Hidden), or its picture (Picture, or
	// ClearPicture to go back to its own logo or letter).
	Project      string          `json:"project,omitempty"`
	Name         *string         `json:"name,omitempty"`
	Hidden       *bool           `json:"hidden,omitempty"`
	Picture      *PictureContent `json:"picture,omitempty"`
	ClearPicture bool            `json:"clearPicture,omitempty"`
	// SessionID and Choice change an agent: "pin", "unpin", "archive" or
	// "unarchive".
	SessionID string `json:"sessionId,omitempty"`
	Choice    string `json:"choice,omitempty"`
	// Seen are agents the user looked at, each with the LastActivityAt it
	// had then; an earlier look than the one kept changes nothing.
	Seen map[string]int64 `json:"seen,omitempty"`
}

// PictureContent is a picture's bytes, base64, and its type: "png",
// "jpeg", "gif", "webp" or "heic".
type PictureContent struct {
	Data string `json:"data"`
	Type string `json:"type"`
}

// ProjectPicture answers ReqProjectPicture.
type ProjectPicture struct {
	Project string `json:"project"`
	// Picture is the picture's name, as Prefs says it.
	Picture string `json:"picture"`
	PictureContent
}

// PrefsSeed is the Mac app's own prefs: Prefs, with each project's
// picture's content by project.
type PrefsSeed struct {
	Prefs    Prefs                     `json:"prefs"`
	Pictures map[string]PictureContent `json:"pictures,omitempty"`
}
