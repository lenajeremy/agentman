package daemon

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// MaxPictureBytes bounds a project's picture: the apps send it shrunk to a
// tile's size, and it crosses the relay to every phone.
const MaxPictureBytes = 512 << 10

// maxAgentChoices bounds the pins and archives kept: choices for agents
// long gone are let go, oldest first.
const maxAgentChoices = 400

// PrefsStore keeps the user's prefs for projects and agents in the config
// folder: prefs.json, and each project's picture in project-pictures.
type PrefsStore struct {
	mu       sync.Mutex
	path     string
	pictures string
	prefs    protocol.Prefs
	onChange func(protocol.Prefs)
}

// NewPrefsStore reads dir/prefs.json; a missing or unreadable one starts
// empty, as prefs are only ever conveniences.
func NewPrefsStore(dir string) *PrefsStore {
	store := &PrefsStore{path: filepath.Join(dir, "prefs.json"), pictures: filepath.Join(dir, "project-pictures")}
	if raw, err := os.ReadFile(store.path); err == nil {
		_ = json.Unmarshal(raw, &store.prefs)
	}
	return store
}

// OnChange is told the prefs after every change.
func (s *PrefsStore) OnChange(fn func(protocol.Prefs)) {
	s.mu.Lock()
	s.onChange = fn
	s.mu.Unlock()
}

// Prefs is a copy of the prefs.
func (s *PrefsStore) Prefs() protocol.Prefs {
	s.mu.Lock()
	defer s.mu.Unlock()
	return clonePrefs(s.prefs)
}

// Change makes one change and keeps it.
func (s *PrefsStore) Change(change protocol.PrefsChange, now time.Time) (protocol.Prefs, error) {
	s.mu.Lock()
	next := clonePrefs(s.prefs)
	var oldPicture string
	switch {
	case change.EditSpace != nil:
		if err := editSpace(&next, *change.EditSpace, change.Projects); err != nil {
			s.mu.Unlock()
			return protocol.Prefs{}, err
		}
	case change.RemoveSpace != "":
		if !removeSpace(&next, change.RemoveSpace) {
			s.mu.Unlock()
			return protocol.Prefs{}, errSpaceGone
		}
	case len(change.SpaceOrder) > 0:
		if !orderSpaces(&next, change.SpaceOrder) {
			s.mu.Unlock()
			return protocol.Prefs{}, errors.New("the spaces changed on another app; try again")
		}
	case change.EnterSpace != nil:
		if *change.EnterSpace != "" && spaceIndex(next, *change.EnterSpace) < 0 {
			s.mu.Unlock()
			return protocol.Prefs{}, errSpaceGone
		}
		next.Space = *change.EnterSpace
	case change.NotifyAllSpaces != nil:
		next.NotifyAllSpaces = *change.NotifyAllSpaces
	case len(change.Seen) > 0:
		// Looking at what was seen already is no change: every app is
		// told of each one.
		if !markSeen(&next, change.Seen) {
			result := clonePrefs(s.prefs)
			s.mu.Unlock()
			return result, nil
		}
	case change.SessionID != "":
		if err := applyChoice(&next, change.SessionID, change.Choice, now); err != nil {
			s.mu.Unlock()
			return protocol.Prefs{}, err
		}
	case change.Project != "":
		pref := next.Projects[change.Project]
		if change.Name != nil {
			pref.Name = cleanName(*change.Name)
		}
		if change.Hidden != nil {
			pref.Hidden = *change.Hidden
		}
		if change.Space != nil {
			if *change.Space != "" && spaceIndex(next, *change.Space) < 0 {
				s.mu.Unlock()
				return protocol.Prefs{}, errSpaceGone
			}
			pref.Space = *change.Space
		}
		if change.ClearPicture {
			oldPicture, pref.Picture = pref.Picture, ""
		}
		if change.Picture != nil {
			name, err := s.writePicture(*change.Picture)
			if err != nil {
				s.mu.Unlock()
				return protocol.Prefs{}, err
			}
			oldPicture, pref.Picture = pref.Picture, name
		}
		setProject(&next, change.Project, pref)
	default:
		s.mu.Unlock()
		return protocol.Prefs{}, errors.New("say which project or agent to change")
	}
	result, err := s.commitLocked(next)
	if err == nil && oldPicture != "" {
		_ = os.Remove(filepath.Join(s.pictures, oldPicture))
	}
	return result, err
}

// Place puts a project seen for the first time in the space the user is
// in, if they are in one and it is in none.
func (s *PrefsStore) Place(project string) {
	s.mu.Lock()
	if project == "" || s.prefs.Space == "" || s.prefs.Projects[project].Space != "" {
		s.mu.Unlock()
		return
	}
	next := clonePrefs(s.prefs)
	pref := next.Projects[project]
	pref.Space = next.Space
	setProject(&next, project, pref)
	_, _ = s.commitLocked(next)
}

// Quiet reports whether the user would rather not hear from an agent in
// project now: they are in a space, the project isn't in it, and they
// haven't asked to hear from every space.
func (s *PrefsStore) Quiet(project string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.prefs.Space != "" && !s.prefs.NotifyAllSpaces && s.prefs.Projects[project].Space != s.prefs.Space
}

// Seed brings the Mac app's own prefs over, once: what is here already
// wins, and a second seed changes nothing.
func (s *PrefsStore) Seed(seed protocol.PrefsSeed) (protocol.Prefs, error) {
	s.mu.Lock()
	if s.prefs.Seeded {
		defer s.mu.Unlock()
		return clonePrefs(s.prefs), nil
	}
	next := clonePrefs(s.prefs)
	for project, pref := range seed.Prefs.Projects {
		mine := next.Projects[project]
		if mine.Name == "" {
			mine.Name = cleanName(pref.Name)
		}
		if !mine.Hidden {
			mine.Hidden = pref.Hidden
		}
		if mine.Picture == "" {
			if picture, ok := seed.Pictures[project]; ok {
				if name, err := s.writePicture(picture); err == nil {
					mine.Picture = name
				}
			}
		}
		setProject(&next, project, mine)
	}
	for _, id := range seed.Prefs.Pinned {
		if !contains(next.Pinned, id) {
			next.Pinned = append(next.Pinned, id)
		}
	}
	next.Archived = mergeTimes(next.Archived, seed.Prefs.Archived)
	next.Unarchived = mergeTimes(next.Unarchived, seed.Prefs.Unarchived)
	next.Seeded = true
	return s.commitLocked(next)
}

// Picture is a project's picture's content.
func (s *PrefsStore) Picture(project string) (protocol.ProjectPicture, error) {
	s.mu.Lock()
	name := s.prefs.Projects[project].Picture
	s.mu.Unlock()
	if name == "" {
		return protocol.ProjectPicture{}, fmt.Errorf("%s has no picture", filepath.Base(project))
	}
	data, err := os.ReadFile(filepath.Join(s.pictures, name))
	if err != nil {
		return protocol.ProjectPicture{}, fmt.Errorf("its picture can't be read: %w", err)
	}
	return protocol.ProjectPicture{
		Project: project, Picture: name,
		PictureContent: protocol.PictureContent{Data: base64.StdEncoding.EncodeToString(data), Type: strings.TrimPrefix(filepath.Ext(name), ".")},
	}, nil
}

// commitLocked keeps next, unlocks, and tells OnChange.
func (s *PrefsStore) commitLocked(next protocol.Prefs) (protocol.Prefs, error) {
	trimChoices(&next)
	raw, err := json.MarshalIndent(next, "", "  ")
	if err == nil {
		err = writeFileAtomic(s.path, raw)
	}
	if err != nil {
		s.mu.Unlock()
		return protocol.Prefs{}, fmt.Errorf("couldn't keep the change: %w", err)
	}
	s.prefs = next
	notify := s.onChange
	result := clonePrefs(next)
	s.mu.Unlock()
	if notify != nil {
		notify(clonePrefs(next))
	}
	return result, nil
}

// writePicture checks a picture is one, of a size a tile needs, and keeps
// it under a new name.
func (s *PrefsStore) writePicture(picture protocol.PictureContent) (string, error) {
	data, err := base64.StdEncoding.DecodeString(picture.Data)
	if err != nil {
		return "", errors.New("the picture didn't arrive whole")
	}
	if len(data) > MaxPictureBytes {
		return "", fmt.Errorf("the picture is too large (%d KB; up to %d KB)", len(data)>>10, MaxPictureBytes>>10)
	}
	kind := pictureType(data)
	if kind == "" {
		return "", errors.New("that isn't a picture Agentman can show (PNG, JPEG, GIF, WebP or HEIC)")
	}
	if err := os.MkdirAll(s.pictures, 0o700); err != nil {
		return "", err
	}
	var id [8]byte
	if _, err := rand.Read(id[:]); err != nil {
		return "", err
	}
	name := hex.EncodeToString(id[:]) + "." + kind
	if err := os.WriteFile(filepath.Join(s.pictures, name), data, 0o600); err != nil {
		return "", err
	}
	return name, nil
}

// pictureType is a picture's type, by its first bytes, or "".
func pictureType(data []byte) string {
	switch {
	case bytes.HasPrefix(data, []byte("\x89PNG\r\n\x1a\n")):
		return "png"
	case bytes.HasPrefix(data, []byte{0xFF, 0xD8, 0xFF}):
		return "jpeg"
	case bytes.HasPrefix(data, []byte("GIF87a")), bytes.HasPrefix(data, []byte("GIF89a")):
		return "gif"
	case len(data) > 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WEBP":
		return "webp"
	case len(data) > 12 && string(data[4:8]) == "ftyp" && strings.HasPrefix(string(data[8:12]), "hei"):
		return "heic"
	}
	return ""
}

// applyChoice pins, unpins, archives or brings back an agent, as the Mac's
// sidebar always has.
func applyChoice(prefs *protocol.Prefs, id, choice string, now time.Time) error {
	at := now.UnixMilli()
	switch choice {
	case "pin":
		prefs.Pinned = append(remove(prefs.Pinned, id), id)
		// A pinned agent is live work again.
		delete(prefs.Archived, id)
		prefs.Unarchived = setTime(prefs.Unarchived, id, at)
	case "unpin":
		prefs.Pinned = remove(prefs.Pinned, id)
	case "archive":
		prefs.Pinned = remove(prefs.Pinned, id)
		delete(prefs.Unarchived, id)
		prefs.Archived = setTime(prefs.Archived, id, at)
	case "unarchive":
		delete(prefs.Archived, id)
		prefs.Unarchived = setTime(prefs.Unarchived, id, at)
	default:
		return fmt.Errorf("%q isn't something to do to an agent", choice)
	}
	return nil
}

// maxSeen bounds the agents whose seen activity is kept: more than any app
// lists.
const maxSeen = 500

// markSeen keeps each agent's latest seen activity, and says whether any
// moved on.
func markSeen(prefs *protocol.Prefs, seen map[string]int64) bool {
	changed := false
	for id, at := range seen {
		if id == "" || at <= 0 || at <= prefs.Seen[id] {
			continue
		}
		if prefs.Seen == nil {
			prefs.Seen = map[string]int64{}
		}
		prefs.Seen[id], changed = at, true
	}
	return changed
}

// Move carries what the user chose for an agent, pinned or archived, and how
// far they saw it, to the id it is listed under now.
func (s *PrefsStore) Move(from, to string) error {
	s.mu.Lock()
	next := clonePrefs(s.prefs)
	moved := false
	for i, id := range next.Pinned {
		if id == from && !contains(next.Pinned, to) {
			next.Pinned[i], moved = to, true
		}
	}
	for _, times := range []map[string]int64{next.Archived, next.Unarchived, next.Seen} {
		if at, ok := times[from]; ok {
			delete(times, from)
			times[to], moved = at, true
		}
	}
	if !moved {
		s.mu.Unlock()
		return nil
	}
	_, err := s.commitLocked(next)
	return err
}

// trimChoices lets the oldest choices go past maxAgentChoices.
func trimChoices(prefs *protocol.Prefs) {
	if len(prefs.Pinned) > maxAgentChoices {
		prefs.Pinned = prefs.Pinned[len(prefs.Pinned)-maxAgentChoices:]
	}
	prefs.Archived = newest(prefs.Archived, maxAgentChoices)
	prefs.Unarchived = newest(prefs.Unarchived, maxAgentChoices)
	prefs.Seen = newest(prefs.Seen, maxSeen)
}

func newest(times map[string]int64, keep int) map[string]int64 {
	if len(times) <= keep {
		return times
	}
	ids := make([]string, 0, len(times))
	for id := range times {
		ids = append(ids, id)
	}
	sort.Slice(ids, func(i, j int) bool { return times[ids[i]] > times[ids[j]] })
	kept := make(map[string]int64, keep)
	for _, id := range ids[:keep] {
		kept[id] = times[id]
	}
	return kept
}

// maxSpaces bounds the spaces: a row of them along the sidebar, each with
// its own shortcut.
const maxSpaces = 9

var errSpaceGone = errors.New("that space was removed on another app")

func spaceIndex(prefs protocol.Prefs, id string) int {
	for i, space := range prefs.Spaces {
		if space.ID == id {
			return i
		}
	}
	return -1
}

// editSpace makes a space, taking in the projects given that are in no
// space yet, or renames one and changes its icon.
func editSpace(prefs *protocol.Prefs, space protocol.Space, projects []string) error {
	name := cleanName(space.Name)
	if name == "" {
		return errors.New("give the space a name")
	}
	icon := strings.TrimSpace(space.Icon)
	if runes := []rune(icon); len(runes) > 16 {
		return errors.New("a space's icon is one emoji")
	}
	if space.ID != "" {
		i := spaceIndex(*prefs, space.ID)
		if i < 0 {
			return errSpaceGone
		}
		prefs.Spaces[i].Name, prefs.Spaces[i].Icon = name, icon
		return nil
	}
	if len(prefs.Spaces) >= maxSpaces {
		return fmt.Errorf("there can be %d spaces at most", maxSpaces)
	}
	var id [4]byte
	if _, err := rand.Read(id[:]); err != nil {
		return err
	}
	made := protocol.Space{ID: "space-" + hex.EncodeToString(id[:]), Name: name, Icon: icon}
	prefs.Spaces = append(prefs.Spaces, made)
	for _, project := range projects {
		pref := prefs.Projects[project]
		if project == "" || (pref.Space != "" && spaceIndex(*prefs, pref.Space) >= 0) {
			continue
		}
		pref.Space = made.ID
		setProject(prefs, project, pref)
	}
	return nil
}

// removeSpace removes a space, leaving its projects in none, and the user
// in every space if they were in it.
func removeSpace(prefs *protocol.Prefs, id string) bool {
	i := spaceIndex(*prefs, id)
	if i < 0 {
		return false
	}
	prefs.Spaces = append(prefs.Spaces[:i:i], prefs.Spaces[i+1:]...)
	for project, pref := range prefs.Projects {
		if pref.Space == id {
			pref.Space = ""
			setProject(prefs, project, pref)
		}
	}
	if prefs.Space == id {
		prefs.Space = ""
	}
	return true
}

// orderSpaces puts the spaces in order, given every one of their ids.
func orderSpaces(prefs *protocol.Prefs, order []string) bool {
	if len(order) != len(prefs.Spaces) {
		return false
	}
	ordered := make([]protocol.Space, 0, len(order))
	for _, id := range order {
		i := spaceIndex(*prefs, id)
		if i < 0 || spaceIndex(protocol.Prefs{Spaces: ordered}, id) >= 0 {
			return false
		}
		ordered = append(ordered, prefs.Spaces[i])
	}
	prefs.Spaces = ordered
	return true
}

func setProject(prefs *protocol.Prefs, project string, pref protocol.ProjectPref) {
	if pref == (protocol.ProjectPref{}) {
		delete(prefs.Projects, project)
		return
	}
	if prefs.Projects == nil {
		prefs.Projects = map[string]protocol.ProjectPref{}
	}
	prefs.Projects[project] = pref
}

func cleanName(name string) string {
	name = strings.Join(strings.Fields(name), " ")
	if runes := []rune(name); len(runes) > 60 {
		name = string(runes[:60])
	}
	return name
}

func clonePrefs(prefs protocol.Prefs) protocol.Prefs {
	out := protocol.Prefs{
		Seeded: prefs.Seeded, Pinned: append([]string(nil), prefs.Pinned...),
		Spaces: append([]protocol.Space(nil), prefs.Spaces...), Space: prefs.Space, NotifyAllSpaces: prefs.NotifyAllSpaces,
	}
	if prefs.Projects != nil {
		out.Projects = make(map[string]protocol.ProjectPref, len(prefs.Projects))
		for key, value := range prefs.Projects {
			out.Projects[key] = value
		}
	}
	out.Archived = mergeTimes(nil, prefs.Archived)
	out.Unarchived = mergeTimes(nil, prefs.Unarchived)
	out.Seen = mergeTimes(nil, prefs.Seen)
	return out
}

// mergeTimes adds extra's times to times, keeping times' own.
func mergeTimes(times, extra map[string]int64) map[string]int64 {
	if len(extra) == 0 {
		return times
	}
	if times == nil {
		times = make(map[string]int64, len(extra))
	}
	for id, at := range extra {
		if _, ok := times[id]; !ok {
			times[id] = at
		}
	}
	return times
}

func setTime(times map[string]int64, id string, at int64) map[string]int64 {
	if times == nil {
		times = map[string]int64{}
	}
	times[id] = at
	return times
}

func remove(list []string, id string) []string {
	out := list[:0:0]
	for _, item := range list {
		if item != id {
			out = append(out, item)
		}
	}
	return out
}

func contains(list []string, id string) bool {
	for _, item := range list {
		if item == id {
			return true
		}
	}
	return false
}

// writeFileAtomic writes through a temporary file, so a crash mid-write
// never leaves half a prefs file.
func writeFileAtomic(path string, data []byte) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}
