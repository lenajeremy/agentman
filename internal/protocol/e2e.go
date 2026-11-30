package protocol

import "encoding/json"

// End-to-end sealing between a Mac and its phones; package e2e has the
// scheme. Additive: a daemon that predates it answers e2e_open with an
// error, and a phone that has never opened a session with this Mac carries
// on unsealed, as before. One that has, never does again.

const (
	// ReqE2EOpen opens a session for the connection it arrives on, with
	// E2EOpen. It always travels unsealed: it is what makes sealing
	// possible. Answered with EvtE2ESession, or an error.
	ReqE2EOpen RequestType = "e2e_open"
	// EvtE2ESession answers it: the Mac's public key, and the session
	// sealed for the phone that asked.
	EvtE2ESession EventType = "e2e_session"
	// EvtE2EReopen tells phones to open a session again: the group key has
	// changed, or a request named a session the Mac doesn't have. Unsealed,
	// so anything can send it; all it can make a phone do is ask again.
	EvtE2EReopen EventType = "e2e_reopen"
)

// Sealed is a body sealed end to end.
type Sealed struct {
	// K names the key: the session a request was sealed in, or the epoch
	// whose group key sealed an event.
	K string `json:"k"`
	// B is the box: nonce, ciphertext and tag, in base64url.
	B string `json:"b"`
}

// SealedBody is what a box holds: the frame's body, numbered. A number no
// higher than the last one taken is a replay, and refused.
type SealedBody struct {
	Seq     uint64          `json:"s"`
	Payload json.RawMessage `json:"p"`
}

// E2EOpen is a phone asking for a session.
type E2EOpen struct {
	// Pub is the phone's public key.
	Pub string `json:"pub"`
	// Nonce is fresh for this request; the answer must hold it.
	Nonce string `json:"nonce"`
	// Proof, from a phone that has just paired by QR code, shows it saw
	// the secret in the code: e2e.PairProof.
	Proof string `json:"proof,omitempty"`
}

// E2ESession is the Mac's answer.
type E2ESession struct {
	// Mac is the Mac's public key.
	Mac string `json:"mac"`
	// Box is SessionGrant, sealed with the device key.
	Box string `json:"box"`
}

// SessionGrant is what the answer seals.
type SessionGrant struct {
	// Nonce is the phone's, given back: this answer is to that request.
	Nonce string `json:"nonce"`
	// Session names the session; the phone's requests are sealed with
	// e2e.RequestKey of it.
	Session string `json:"session"`
	// Epoch names the group key, which the Mac's events are sealed with.
	Epoch string `json:"epoch"`
	Group string `json:"group"`
	// Seq is the number of the last event sealed with it so far: the phone
	// takes only later ones, so none sent before this session can be
	// played to it again.
	Seq uint64 `json:"seq"`
}

// MaxFrameHeader, on the relay's answer to a daemon's connection, is the
// largest frame it takes from that daemon, in bytes. A sealed frame is a
// third bigger than the frame it seals; a relay that doesn't say takes
// 4 MiB.
const MaxFrameHeader = "X-Agentman-Max-Frame"
