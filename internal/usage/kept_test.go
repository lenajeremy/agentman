package usage

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

const (
	runID   = "0b1c2d3e-4f50-4617-8899-aabbccddeeff"
	runID2  = "1b1c2d3e-4f50-4617-8899-aabbccddeeff"
	usersID = "2b1c2d3e-4f50-4617-8899-aabbccddeeff"
)

// agyRun writes a conversation with one call of input tokens, made
// at at, worked in folder.
func agyRun(t *testing.T, path, folder string, at time.Time, input uint64, response string) {
	t.Helper()
	generation := pb{}.bytes(1, pb{}.
		varint(3, 1417).
		bytes(4, agyUsage(1417, input, 30, 0, 900, response)).
		bytes(9, pb{}.bytes(4, timestamp(at))).
		bytes(19, []byte("Gemini 3.8 Flash (High)")))
	step := pb{}.
		bytes(8, timestamp(at.Add(time.Second))).
		bytes(9, agyUsage(1417, input, 30, 0, 900, response))
	// Where agy writes the folder a conversation worked in.
	meta := pb{}.bytes(1, []byte("file://"+folder)).bytes(2, timestamp(at))
	sqliteDB(t, path, `
		create table gen_metadata (idx integer, data blob);
		create table steps (idx integer, metadata blob);
		create table trajectory_metadata_blob (data blob);
		insert into gen_metadata values (0, X'`+hex.EncodeToString(generation)+`');
		insert into steps values (0, X'`+hex.EncodeToString(step)+`');
		insert into trajectory_metadata_blob values (X'`+hex.EncodeToString(meta)+`');`)
}

func summaries(t *testing.T, s *Scanner, now time.Time) string {
	t.Helper()
	var all []any
	for _, days := range []int{0, 1, 7, 30} {
		all = append(all, s.Summary(context.Background(), days, now))
	}
	out, err := json.Marshal(all)
	if err != nil {
		t.Fatal(err)
	}
	return string(out)
}

// What a deleted conversation cost stays in Usage, every range of it, the
// same whether the conversation is there or gone, and after a restart.
func TestAKeptConversationCountsTheSameOnceDeleted(t *testing.T) {
	home := t.TempDir()
	now := time.Now()
	conversations := filepath.Join(home, ".gemini", "antigravity-cli", "conversations")
	run := filepath.Join(conversations, runID+".db")
	agyRun(t, run, "/private/var/folders/x/T/agentman-sub-123", now.Add(-3*time.Hour), 2000, "resp-run")
	agyRun(t, filepath.Join(conversations, usersID+".db"), "/Users/me/code/app", now.Add(-26*time.Hour), 500, "resp-user")
	// The IDE's copy of the run, which agy's command doesn't delete.
	ide := filepath.Join(home, ".gemini", "antigravity", "conversations", runID+".db")
	agyRun(t, ide, "/private/var/folders/x/T/agentman-sub-123", now.Add(-3*time.Hour), 2000, "resp-run")
	keptFile := filepath.Join(home, ".agentman", "usage-kept.jsonl")

	s := NewScanner(home, WithCatalog(prices), WithKept(keptFile))
	before := summaries(t, s, now)
	kept, err := s.KeepAntigravity(context.Background(), runID, usersID+"x", "4b1c2d3e-4f50-4617-8899-aabbccddeeff")
	if err != nil || !slices.Equal(kept, []string{runID}) {
		t.Fatalf("kept %v, %v; want the run alone: one isn't an ID, one isn't there", kept, err)
	}
	if got := summaries(t, s, now); got != before {
		t.Fatalf("kept but not yet deleted, it counts twice:\n%s\nwant\n%s", got, before)
	}
	if err := os.Remove(run); err != nil {
		t.Fatal(err)
	}
	if got := summaries(t, s, now); got != before {
		t.Fatalf("deleted, with the IDE's copy left:\n%s\nwant\n%s", got, before)
	}
	if err := os.Remove(ide); err != nil {
		t.Fatal(err)
	}
	if got := summaries(t, s, now); got != before {
		t.Fatalf("deleted everywhere:\n%s\nwant\n%s", got, before)
	}
	if got := summaries(t, NewScanner(home, WithCatalog(prices), WithKept(keptFile)), now); got != before {
		t.Fatalf("after a restart:\n%s\nwant\n%s", got, before)
	}
	if got := summaries(t, NewScanner(home, WithCatalog(prices)), now); got == before {
		t.Fatal("without the kept file the run still counts: the test proves nothing")
	}
}

// The file is added to a line at a time: a last line cut off by a crash is
// passed over, and the rest is read. One that can't be read keeps nothing
// more, so nothing is deleted whose usage would be lost.
func TestTheKeptFileSurvivesACrashAndRefusesWhenUnreadable(t *testing.T) {
	home := t.TempDir()
	now := time.Now()
	conversations := filepath.Join(home, ".gemini", "antigravity-cli", "conversations")
	for i, id := range []string{runID, runID2} {
		agyRun(t, filepath.Join(conversations, id+".db"), "/tmp/agentman-sub-9", now.Add(-time.Hour), uint64(100*(i+1)), "resp-"+id)
	}
	keptFile := filepath.Join(home, "kept.jsonl")
	s := NewScanner(home, WithCatalog(prices), WithKept(keptFile))
	before := summaries(t, s, now)
	if _, err := s.KeepAntigravity(context.Background(), runID); err != nil {
		t.Fatal(err)
	}
	f, err := os.OpenFile(keptFile, os.O_APPEND|os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = f.WriteString(`{"id":"` + runID2 + `","copies":[{"path":"x","calls":[`)
	_ = f.Close()
	_ = os.Remove(filepath.Join(conversations, runID+".db"))
	if got := summaries(t, NewScanner(home, WithCatalog(prices), WithKept(keptFile)), now); got != before {
		t.Fatalf("the whole line before the cut-off one was lost:\n%s\nwant\n%s", got, before)
	}

	unreadable := filepath.Join(home, "a-folder")
	if err := os.MkdirAll(unreadable, 0o700); err != nil {
		t.Fatal(err)
	}
	s = NewScanner(home, WithCatalog(prices), WithKept(unreadable))
	if kept, err := s.KeepAntigravity(context.Background(), runID2); err == nil || len(kept) != 0 {
		t.Fatalf("kept %v in a file it couldn't read, err %v", kept, err)
	}
	if kept, err := NewScanner(home, WithCatalog(prices)).KeepAntigravity(context.Background(), runID2); err == nil || len(kept) != 0 {
		t.Fatalf("kept %v with no file to keep it in, err %v", kept, err)
	}
}

// Agentman's own runs are told by the folder Agentman made for each; the
// user's conversations, wherever they worked, are never among them.
func TestOnlyAgentmansRunsAreFound(t *testing.T) {
	home := t.TempDir()
	at := time.Now().Add(-time.Hour)
	conversations := filepath.Join(home, ".gemini", "antigravity-cli", "conversations")
	agyRun(t, filepath.Join(conversations, runID+".db"), "/private/var/folders/x8/abc/T/agentman-sub-2906357869", at, 1, "a")
	agyRun(t, filepath.Join(conversations, runID2+".db"), "/tmp/agentman-sub-7", at, 1, "b")
	for i, folder := range []string{
		"/Users/me/Desktop/all/agentman",
		"/Users/me/agentman-sub-12/app",
		"/Users/me/agentman-sub-notes",
	} {
		id := string(rune('3'+i)) + usersID[1:]
		agyRun(t, filepath.Join(conversations, id+".db"), folder, at, 1, id)
	}
	sqliteDB(t, filepath.Join(conversations, "not-an-id.db"), `create table trajectory_metadata_blob (data blob);
		insert into trajectory_metadata_blob values (X'`+hex.EncodeToString([]byte("file:///tmp/agentman-sub-1"))+`');`)

	runs, err := NewScanner(home, WithCatalog(prices)).AgentmanAntigravityRuns(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, r := range runs {
		ids = append(ids, r.ID)
	}
	slices.Sort(ids)
	if !slices.Equal(ids, []string{runID, runID2}) {
		t.Fatalf("found %v, want Agentman's two runs alone", ids)
	}
}

// The kept file is the only record of what deleted conversations cost: a
// line written by the first version that kept them is read the same by every
// version after it.
func TestAKeptLineFromTheFirstVersionStillReads(t *testing.T) {
	keptFile := filepath.Join(t.TempDir(), "usage-kept.jsonl")
	line := `{"id":"0b1c2d3e-4f50-4617-8899-aabbccddeeff","keptAt":"2026-12-17T23:23:16.120547Z","copies":[{"path":"/gone/0b1c2d3e-4f50-4617-8899-aabbccddeeff.db","calls":[{"Record":{"Agent":"antigravity","Session":"0b1c2d3e-4f50-4617-8899-aabbccddeeff","Model":"gemini-3.8-flash","Provider":"google","At":"2026-12-17T20:30:00Z","Tokens":{"input":2000,"cacheRead":900,"cacheWrite":0,"output":30},"CacheWrite1h":0,"Context":2900,"Key":"","Mode":"","Credits":0},"Keys":["11:resp-run"],"Timed":2}]}]}`
	if err := os.WriteFile(keptFile, []byte(line+"\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	_, kept := loadKeptUsage(keptFile)
	calls := keptCalls(kept)["/gone/0b1c2d3e-4f50-4617-8899-aabbccddeeff.db"]
	if len(calls) != 1 {
		t.Fatalf("read %+v", kept)
	}
	r := calls[0].record
	if r.Agent != protocol.KindAntigravity || r.Session != runID || r.Model != "gemini-3.8-flash" || r.Provider != "google" ||
		!r.At.Equal(time.Date(2026, 12, 17, 20, 30, 0, 0, time.UTC)) || r.Context != 2900 ||
		r.Tokens != (protocol.Tokens{Input: 2000, CacheRead: 900, Output: 30}) ||
		!slices.Equal(calls[0].keys, []string{"11:resp-run"}) || calls[0].timed != 2 {
		t.Fatalf("read %+v", calls[0])
	}
}
