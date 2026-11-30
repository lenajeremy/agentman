package protocol

// The relay this Mac reaches its phones through, and switching it: the Mac
// app's alone, like devices. A phone can't move the Mac off the relay it
// reaches it by.

const (
	// ReqRelay asks which relay this Mac uses, answered with an EvtRelay.
	ReqRelay RequestType = "relay"
	// ReqCheckRelay asks whether RelayURL answers as a relay, answered with
	// an EvtRelay whose OK says so.
	ReqCheckRelay RequestType = "check_relay"
	// ReqSetRelay makes RelayURL this Mac's relay from the next start ("" is
	// Agentman's own). Every paired device is let go, as its pairing is on
	// the old relay; the Mac app then restarts the daemon. Answered with an
	// EvtRelay.
	ReqSetRelay RequestType = "set_relay"
	EvtRelay    EventType   = "relay"
)

// RelayInfo is a relay: the one in use, or one checked.
type RelayInfo struct {
	// URL is the relay's address, as the daemon spells it.
	URL string `json:"url"`
	// Default is true when it is Agentman's own relay.
	Default bool `json:"default,omitempty"`
	// FixedBy names what chose the relay at start, when the Mac app can't
	// change it: "the -relay flag", "AGENTMAN_RELAY".
	FixedBy string `json:"fixedBy,omitempty"`
	// Off is true when the daemon runs without a relay.
	Off bool `json:"off,omitempty"`
	// OK, Version and Error answer a check: whether it answers as a relay,
	// the version it says, or why not.
	OK      bool   `json:"ok,omitempty"`
	Version string `json:"version,omitempty"`
	Error   string `json:"error,omitempty"`
}
