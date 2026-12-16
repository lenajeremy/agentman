package protocol

// The library: the projects agents have worked in, and the sessions that
// aren't running now. The daemon keeps it on disk, so the Mac's sidebar
// still has both after the computer restarts.

const (
	// ReqLibrary asks for the library, answered with an EvtLibrary, which is
	// also sent to the apps on this Mac whenever it changes.
	ReqLibrary RequestType = "library"
	EvtLibrary EventType   = "library"
	// ReqRemoveProject takes a project (Path, as SavedProject.ID) off the
	// library, with its sessions, until an agent works in it again. Nothing
	// on disk changes. Answered with an EvtLibrary.
	ReqRemoveProject RequestType = "remove_project"
)

// Library is every saved project, and the sessions in them to come back to.
type Library struct {
	Projects []SavedProject `json:"projects"`
	Sessions []SavedSession `json:"sessions"`
}

// SavedProject is a project an agent has worked in.
type SavedProject struct {
	// ID is its main checkout's folder (Session.Project), or the folder
	// itself when it is in no repository.
	ID string `json:"id"`
	// UsedAt is when an agent was last at work in it, in milliseconds.
	UsedAt int64 `json:"usedAt"`
}

// SavedSession is a session that isn't running, under its conversation's own
// id, as an ended session is listed.
type SavedSession struct {
	Session Session `json:"session"`
	// Project is its project's ID. A paused session's may be one that isn't
	// saved, such as the home folder.
	Project string `json:"project"`
	// Paused is set when it was open until the computer or Agentman
	// stopped; otherwise the user, or the agent, closed it.
	Paused bool `json:"paused,omitempty"`
	// ClosedAt is when it closed, in milliseconds; 0 while paused.
	ClosedAt int64 `json:"closedAt,omitempty"`
}
