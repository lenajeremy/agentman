// Package e2e seals what a Mac and its phones say to each other, so the
// relay between them carries it without being able to read it or change it.
//
// Each side has an X25519 key. When a phone pairs by scanning the Mac's QR
// code it learns the Mac's public key there, along with a one-time secret,
// neither of which ever passes through the relay; it sends its own public
// key back with proof that it holds the secret. From then on the two derive
// the same device key from their keys, and nothing else can.
//
// Every connection then opens a session. The phone sends a fresh nonce; the
// Mac answers, sealed with the device key, with a session id and the group
// key for the Mac's current epoch. The phone seals its requests with a key
// derived from the device key and the session, numbered so the relay can't
// replay one; the Mac seals what it sends with the group key, which every
// phone with a session holds, numbered the same way. The group key belongs
// to one run of the daemon, and is replaced when a device is removed, so a
// removed phone can read nothing sent after it.
//
// Sealing is AES-256-GCM with a random 96-bit nonce; the box is the nonce
// followed by the ciphertext and its tag, in unpadded base64url. Each box is
// bound by its additional data to the frame it travels in.
package e2e

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hkdf"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"errors"
	"io"
)

// KeySize is the length of every symmetric key, and of an X25519 key.
const KeySize = 32

const nonceSize = 12

// salt names this scheme in every key derived, so a key made for it is
// never one made for anything else.
const salt = "agentman e2e v1"

var (
	// ErrOpen is a box that doesn't open: the wrong key, or changed on the
	// way.
	ErrOpen = errors.New("e2e: sealed box does not open")
	// ErrKey is a key of the wrong shape.
	ErrKey = errors.New("e2e: malformed key")
)

// Encode is the text form of keys, nonces and boxes: unpadded base64url.
func Encode(b []byte) string { return base64.RawURLEncoding.EncodeToString(b) }

// Decode reads Encode's form.
func Decode(s string) ([]byte, error) { return base64.RawURLEncoding.DecodeString(s) }

// NewKey is a new X25519 private key.
func NewKey() (*ecdh.PrivateKey, error) { return ecdh.X25519().GenerateKey(rand.Reader) }

// ParsePrivate reads a private key in Encode's form.
func ParsePrivate(s string) (*ecdh.PrivateKey, error) {
	raw, err := Decode(s)
	if err != nil || len(raw) != KeySize {
		return nil, ErrKey
	}
	return ecdh.X25519().NewPrivateKey(raw)
}

// ParsePublic reads a public key in Encode's form.
func ParsePublic(s string) (*ecdh.PublicKey, error) {
	raw, err := Decode(s)
	if err != nil || len(raw) != KeySize {
		return nil, ErrKey
	}
	return ecdh.X25519().NewPublicKey(raw)
}

// Random is n random bytes.
func Random(n int) []byte {
	b := make([]byte, n)
	if _, err := io.ReadFull(rand.Reader, b); err != nil {
		panic("e2e: no randomness: " + err.Error())
	}
	return b
}

// DeviceKey is the key a Mac and one phone share, from either side: own is
// this side's private key, peer the other's public key. It is bound to both
// public keys, the Mac's first.
func DeviceKey(own *ecdh.PrivateKey, peer *ecdh.PublicKey, macPub, phonePub []byte) ([]byte, error) {
	shared, err := own.ECDH(peer)
	if err != nil {
		return nil, ErrKey
	}
	info := append(append([]byte("device\x00"), macPub...), phonePub...)
	return hkdf.Key(sha256.New, shared, []byte(salt), string(info), KeySize)
}

// RequestKey is the key a phone seals its requests with in one session.
func RequestKey(deviceKey, session []byte) ([]byte, error) {
	info := append([]byte("requests\x00"), session...)
	return hkdf.Key(sha256.New, deviceKey, []byte(salt), string(info), KeySize)
}

// PairProof is what a phone that scanned the Mac's QR code sends with its
// public key: proof it saw the secret in the code, which the relay never
// does.
func PairProof(secret, phonePub, macPub []byte) []byte {
	mac := hmac.New(sha256.New, secret)
	mac.Write([]byte("pair\x00"))
	mac.Write(phonePub)
	mac.Write(macPub)
	return mac.Sum(nil)
}

// ProofMatches compares a proof in constant time.
func ProofMatches(secret, phonePub, macPub, proof []byte) bool {
	return hmac.Equal(PairProof(secret, phonePub, macPub), proof)
}

// SessionAAD binds the Mac's answer to a session request to the phone that
// made it.
func SessionAAD(phonePub []byte) []byte {
	return append([]byte("session\x00"), phonePub...)
}

// RequestAAD binds a sealed request to its frame.
func RequestAAD(id string) []byte { return []byte("request\x00" + id) }

// EventAAD binds a sealed event to its frame, and to the request it
// answers, if any.
func EventAAD(id, replyTo string) []byte { return []byte("event\x00" + id + "\x00" + replyTo) }

// UploadAAD binds a sealed upload: an image a phone leaves with the relay
// for the Mac to collect, sealed with a key of its own that goes in the
// sealed message naming it.
var UploadAAD = []byte("upload")

// SealedUploadType is the content type of a sealed upload at the relay.
const SealedUploadType = "application/x-agentman-sealed"

// OpenBytes opens a box as raw bytes rather than text: a sealed upload.
func OpenBytes(key, box, aad []byte) ([]byte, error) {
	aead, err := newAEAD(key)
	if err != nil {
		return nil, err
	}
	if len(box) < nonceSize+aead.Overhead() {
		return nil, ErrOpen
	}
	plain, err := aead.Open(nil, box[:nonceSize], box[nonceSize:], aad)
	if err != nil {
		return nil, ErrOpen
	}
	return plain, nil
}

// SealBytes seals plaintext into a box as raw bytes: OpenBytes' inverse.
func SealBytes(key, plaintext, aad []byte) ([]byte, error) {
	aead, err := newAEAD(key)
	if err != nil {
		return nil, err
	}
	nonce := Random(nonceSize)
	return aead.Seal(append([]byte(nil), nonce...), nonce, plaintext, aad), nil
}

// Seal seals plaintext with key, bound to aad.
func Seal(key, plaintext, aad []byte) (string, error) {
	aead, err := newAEAD(key)
	if err != nil {
		return "", err
	}
	return sealWith(aead, Random(nonceSize), plaintext, aad), nil
}

func sealWith(aead cipher.AEAD, nonce, plaintext, aad []byte) string {
	return Encode(aead.Seal(append([]byte(nil), nonce...), nonce, plaintext, aad))
}

// Open opens a box Seal made with the same key and aad.
func Open(key []byte, box string, aad []byte) ([]byte, error) {
	aead, err := newAEAD(key)
	if err != nil {
		return nil, err
	}
	raw, err := Decode(box)
	if err != nil || len(raw) < nonceSize+aead.Overhead() {
		return nil, ErrOpen
	}
	plain, err := aead.Open(nil, raw[:nonceSize], raw[nonceSize:], aad)
	if err != nil {
		return nil, ErrOpen
	}
	return plain, nil
}

func newAEAD(key []byte) (cipher.AEAD, error) {
	if len(key) != KeySize {
		return nil, ErrKey
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, ErrKey
	}
	return cipher.NewGCM(block)
}
