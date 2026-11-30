package relay

import "testing"

type nopConn struct{}

func (nopConn) Send([]byte) error { return nil }
func (nopConn) Close() error      { return nil }

// Past the cap, the list forgotten is one of a daemon that is away, never
// a connected one's: its removed devices would hear its broadcasts.
func TestALiveDaemonsRemovalsAreNeverForgotten(t *testing.T) {
	saved := maxRemovedAccounts
	maxRemovedAccounts = 2
	defer func() { maxRemovedAccounts = saved }()
	h := NewHub()
	h.AddDaemon("live", nopConn{})
	h.SetRemoved("live", []string{"t1"})
	h.SetRemoved("away", []string{"t2"})
	h.SetRemoved("newer", []string{"t3"})
	if !h.Removed("live", "t1") {
		t.Fatal("a connected daemon's removals were forgotten")
	}
	if h.Removed("away", "t2") {
		t.Fatal("the away daemon's list should have gone first")
	}
	if !h.Removed("newer", "t3") {
		t.Fatal("the newest list wasn't kept")
	}
}
