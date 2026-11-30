package e2e

import (
	"bytes"
	"crypto/ecdh"
	"crypto/sha256"
	"encoding/json"
	"flag"
	"os"
	"path/filepath"
	"testing"
)

var update = flag.Bool("update", false, "rewrite testdata/vectors.json")

func TestSealOpens(t *testing.T) {
	key := Random(KeySize)
	box, err := Seal(key, []byte("hello"), []byte("aad"))
	if err != nil {
		t.Fatal(err)
	}
	plain, err := Open(key, box, []byte("aad"))
	if err != nil || string(plain) != "hello" {
		t.Fatalf("%q %v", plain, err)
	}
	if _, err := Open(key, box, []byte("other frame")); err == nil {
		t.Fatal("opened under another frame's data")
	}
	if _, err := Open(Random(KeySize), box, []byte("aad")); err == nil {
		t.Fatal("opened with another key")
	}
	raw, _ := Decode(box)
	raw[len(raw)-1] ^= 1
	if _, err := Open(key, Encode(raw), []byte("aad")); err == nil {
		t.Fatal("opened a changed box")
	}
	if _, err := Open(key, "", nil); err == nil {
		t.Fatal("opened nothing")
	}
	again, _ := Seal(key, []byte("hello"), []byte("aad"))
	if again == box {
		t.Fatal("two seals of the same thing are the same box")
	}
}

func TestBothSidesDeriveTheSameDeviceKey(t *testing.T) {
	mac, _ := NewKey()
	phone, _ := NewKey()
	macPub, phonePub := mac.PublicKey().Bytes(), phone.PublicKey().Bytes()
	a, err := DeviceKey(mac, phone.PublicKey(), macPub, phonePub)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := DeviceKey(phone, mac.PublicKey(), macPub, phonePub)
	if !bytes.Equal(a, b) {
		t.Fatal("the two sides derived different keys")
	}
	other, _ := NewKey()
	c, _ := DeviceKey(other, mac.PublicKey(), macPub, other.PublicKey().Bytes())
	if bytes.Equal(a, c) {
		t.Fatal("another phone derived the same key")
	}
}

func TestProof(t *testing.T) {
	secret := Random(16)
	proof := PairProof(secret, []byte("phone"), []byte("mac"))
	if !ProofMatches(secret, []byte("phone"), []byte("mac"), proof) {
		t.Fatal("a good proof failed")
	}
	if ProofMatches(Random(16), []byte("phone"), []byte("mac"), proof) {
		t.Fatal("a proof passed for another secret")
	}
	if ProofMatches(secret, []byte("other phone"), []byte("mac"), proof) {
		t.Fatal("a proof passed for another phone's key")
	}
}

// vectors are fixed inputs and what they must come to, so the phone's
// implementation can be held to this one: mobile/lib/e2e.test.mts reads the
// same file.
type vectors struct {
	MacPrivate   string `json:"macPrivate"`
	PhonePrivate string `json:"phonePrivate"`
	MacPublic    string `json:"macPublic"`
	PhonePublic  string `json:"phonePublic"`
	DeviceKey    string `json:"deviceKey"`
	Session      string `json:"session"`
	RequestKey   string `json:"requestKey"`
	Secret       string `json:"secret"`
	Proof        string `json:"proof"`
	Nonce        string `json:"nonce"`
	Plaintext    string `json:"plaintext"`
	RequestID    string `json:"requestId"`
	RequestBox   string `json:"requestBox"`
	EventID      string `json:"eventId"`
	ReplyTo      string `json:"replyTo"`
	Group        string `json:"group"`
	EventBox     string `json:"eventBox"`
	SessionBox   string `json:"sessionBox"`
}

func fixed(label string) []byte {
	sum := sha256.Sum256([]byte(label))
	return sum[:]
}

func TestVectors(t *testing.T) {
	mac, _ := ecdh.X25519().NewPrivateKey(fixed("mac"))
	phone, _ := ecdh.X25519().NewPrivateKey(fixed("phone"))
	macPub, phonePub := mac.PublicKey().Bytes(), phone.PublicKey().Bytes()
	deviceKey, _ := DeviceKey(mac, phone.PublicKey(), macPub, phonePub)
	session := fixed("session")[:16]
	requestKey, _ := RequestKey(deviceKey, session)
	secret := fixed("secret")[:16]
	nonce := fixed("nonce")[:nonceSize]
	group := fixed("group")
	plaintext := `{"s":1,"p":{"type":"list_sessions"}}`

	seal := func(key, aad []byte) string {
		aead, _ := newAEAD(key)
		return sealWith(aead, nonce, []byte(plaintext), aad)
	}
	got := vectors{
		MacPrivate: Encode(mac.Bytes()), PhonePrivate: Encode(phone.Bytes()),
		MacPublic: Encode(macPub), PhonePublic: Encode(phonePub),
		DeviceKey: Encode(deviceKey), Session: Encode(session), RequestKey: Encode(requestKey),
		Secret: Encode(secret), Proof: Encode(PairProof(secret, phonePub, macPub)),
		Nonce: Encode(nonce), Plaintext: plaintext,
		RequestID: "r1", RequestBox: seal(requestKey, RequestAAD("r1")),
		EventID: "e1", ReplyTo: "r1", Group: Encode(group), EventBox: seal(group, EventAAD("e1", "r1")),
		SessionBox: seal(deviceKey, SessionAAD(phonePub)),
	}
	path := filepath.Join("testdata", "vectors.json")
	if *update {
		data, _ := json.MarshalIndent(got, "", "  ")
		if err := os.WriteFile(path, append(data, '\n'), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var want vectors
	if err := json.Unmarshal(data, &want); err != nil {
		t.Fatal(err)
	}
	if got != want {
		t.Fatalf("vectors changed:\n got %+v\nwant %+v", got, want)
	}
	// And each box opens.
	for _, c := range []struct {
		key []byte
		box string
		aad []byte
	}{
		{requestKey, want.RequestBox, RequestAAD("r1")},
		{group, want.EventBox, EventAAD("e1", "r1")},
		{deviceKey, want.SessionBox, SessionAAD(phonePub)},
	} {
		if plain, err := Open(c.key, c.box, c.aad); err != nil || string(plain) != plaintext {
			t.Fatalf("%q %v", plain, err)
		}
	}
}
