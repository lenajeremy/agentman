// Package relay implements the stateless message relay between a user's
// daemon and their phone.
//
// The defining constraint: the relay persistently stores no transcripts,
// messages, session lists, or accounts. It matches sockets and forwards bytes,
// retaining only live connections and short-lived pairing/last-seen state in
// memory.
//
// This removes persistent transcript storage, but not trust: payloads are not
// end-to-end encrypted and a relay operator can inspect live traffic. Users who
// do not accept that boundary should self-host the relay.
//
// Two things would normally force a database, and both are avoided here:
//
//   - Device credentials. Instead of storing issued tokens, the relay signs
//     them and re-verifies the signature on each connection. See token.go.
//   - User accounts. The account is derived from the daemon's own token, so
//     multiple users share a relay with no registration step and no user table.
package relay

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"
)

// Errors returned by VerifyDeviceToken.
var (
	ErrTokenMalformed = errors.New("relay: malformed token")
	ErrTokenSignature = errors.New("relay: bad token signature")
	ErrTokenExpired   = errors.New("relay: token expired")
)

// DeviceTokenTTL is how long a paired phone stays authorized. Long, because
// re-pairing means physically fetching a code from the Mac, and the token
// grants access only to that one account's live sockets.
const DeviceTokenTTL = 365 * 24 * time.Hour

// AccountID identifies one user's daemon-and-devices group.
type AccountID string

// DeriveAccount computes the account for a daemon token.
//
// Deriving rather than registering is what keeps the relay free of a user
// table: the same daemon token always maps to the same account, and the relay
// never needs to have seen it before. The relay sees the token during bearer
// authentication but does not store or transmit it onward; only this hash is
// used for routing.
func DeriveAccount(daemonToken string) AccountID {
	sum := sha256.Sum256([]byte("agentman-account\x00" + daemonToken))
	// 128 bits keeps cross-account routing collision-resistant even at public
	// relay scale. The earlier 64-bit truncation made a birthday collision a
	// realistic long-term multi-tenant risk.
	return AccountID(hex.EncodeToString(sum[:])[:32])
}

// deviceClaims is the body of a device token.
type deviceClaims struct {
	Account AccountID `json:"acc"`
	// Issued and Expires are unix seconds.
	Issued  int64 `json:"iat"`
	Expires int64 `json:"exp"`
	// Nonce keeps two tokens minted in the same second distinct, so a device
	// can be identified in logs without the relay storing anything.
	Nonce string `json:"jti"`
}

// MintDeviceToken issues a signed token for a paired device.
//
// This is a small HMAC construction rather than a JWT library: the relay is
// both the only issuer and the only verifier, so there is no algorithm
// negotiation to get wrong and no reason to carry the dependency.
func MintDeviceToken(secret string, account AccountID, nonce string) (string, error) {
	if secret == "" {
		return "", errors.New("relay: signing secret is empty")
	}
	now := time.Now()
	claims := deviceClaims{
		Account: account,
		Issued:  now.Unix(),
		Expires: now.Add(DeviceTokenTTL).Unix(),
		Nonce:   nonce,
	}
	body, err := json.Marshal(claims)
	if err != nil {
		return "", err
	}
	encoded := base64.RawURLEncoding.EncodeToString(body)
	return encoded + "." + sign(secret, encoded), nil
}

// VerifyDeviceToken checks a token's signature and expiry, returning the
// account it authorizes. Nothing is looked up; the token carries its own proof.
func VerifyDeviceToken(secret, token string) (AccountID, error) {
	account, _, err := VerifyDevice(secret, token)
	return account, err
}

// VerifyDevice is VerifyDeviceToken that also names the pairing the token
// came from: "p" and 16 hex digits, the same however often that phone
// connects, and different for every other pairing, even of the account's
// other phones. It is a hash, so nothing of the token travels with it.
// Empty for a token minted without a nonce.
func VerifyDevice(secret, token string) (AccountID, string, error) {
	claims, err := verifyDeviceClaims(secret, token)
	if err != nil {
		return "", "", err
	}
	pairing := ""
	if claims.Nonce != "" {
		sum := sha256.Sum256([]byte(string(claims.Account) + "\x00" + pairingSeed(claims.Nonce)))
		pairing = "p" + hex.EncodeToString(sum[:8])
	}
	return claims.Account, pairing, nil
}

// VerifyDeviceTokenID is VerifyDevice that also names the token itself: "t"
// and 16 hex digits, different for every pairing, even of one phone paired
// twice. The pairing names a phone for showing it; the token is what a
// daemon removes. The pairing can't be: it comes from the id the phone
// paired with, which the phone chose, so a second phone could pair as the
// first and share its pairing. Empty for a token minted without a nonce.
func VerifyDeviceTokenID(secret, token string) (AccountID, string, string, error) {
	claims, err := verifyDeviceClaims(secret, token)
	if err != nil {
		return "", "", "", err
	}
	account, pairing, _ := VerifyDevice(secret, token)
	tokenID := ""
	if claims.Nonce != "" {
		sum := sha256.Sum256([]byte(string(claims.Account) + "\x00token\x00" + claims.Nonce))
		tokenID = "t" + hex.EncodeToString(sum[:8])
	}
	return account, pairing, tokenID, nil
}

// TokenOfConnection is the token in a connection's name,
// account-p<pairing>-t<token>-<moment>, or "" for a name without one.
func TokenOfConnection(name string) string {
	parts := strings.Split(name, "-")
	if len(parts) >= 4 && len(parts[2]) == 17 && parts[2][0] == 't' {
		return parts[2]
	}
	return ""
}

// installPrefix marks a device id an app install named itself with, kept
// across its pairings (mobile/lib/install.ts).
const installPrefix = "install-"

// pairingSeed is what a pairing's name is made from. The nonce is the device
// id the app paired with and a random part ("<device>:<random>"). An install's
// own id is kept across its pairings, so the same phone paired again is the
// same device; any other id ("phone", from apps before it) is the same for
// every phone, so the random part is what tells pairings apart.
func pairingSeed(nonce string) string {
	if at := strings.LastIndex(nonce, ":"); at > 0 {
		if device := nonce[:at]; strings.HasPrefix(device, installPrefix) && len(device) > len(installPrefix)+8 {
			return "install\x00" + device
		}
	}
	return nonce
}

func verifyDeviceClaims(secret, token string) (deviceClaims, error) {
	if secret == "" {
		return deviceClaims{}, ErrTokenSignature
	}
	encoded, signature, ok := strings.Cut(token, ".")
	if !ok || encoded == "" || signature == "" {
		return deviceClaims{}, ErrTokenMalformed
	}
	// Constant time: a leaky comparison here would let an attacker discover a
	// valid signature byte by byte.
	if !hmac.Equal([]byte(signature), []byte(sign(secret, encoded))) {
		return deviceClaims{}, ErrTokenSignature
	}

	body, err := base64.RawURLEncoding.DecodeString(encoded)
	if err != nil {
		return deviceClaims{}, ErrTokenMalformed
	}
	var claims deviceClaims
	if err := json.Unmarshal(body, &claims); err != nil {
		return deviceClaims{}, ErrTokenMalformed
	}
	if claims.Account == "" {
		return deviceClaims{}, ErrTokenMalformed
	}
	if time.Now().Unix() > claims.Expires {
		return deviceClaims{}, ErrTokenExpired
	}
	return claims, nil
}

func sign(secret, encoded string) string {
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(encoded))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

// FormatPairingCode renders a code in a readable form.
//
// Split into two groups so a human can transcribe it without losing their
// place. Every digit is random; the grouping carries no account information.
func FormatPairingCode(code string) string {
	if len(code) != pairingCodeDigits {
		return code
	}
	middle := len(code) / 2
	return fmt.Sprintf("%s %s", code[:middle], code[middle:])
}
