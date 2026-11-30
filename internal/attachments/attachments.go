// Package attachments collects images a phone sent and keeps them on disk for
// as long as they are worth keeping.
//
// An agent cannot be handed bytes. The daemon drives it by typing into a tmux
// pane, so the only way to give it a picture is to put the picture somewhere
// and type where that is — which is also exactly what a person does when they
// drag a file into a terminal. It works on Linux, over SSH and in a detached
// session, none of which is true of setting the system clipboard and sending
// Ctrl-V.
package attachments

import (
	"context"
	"crypto/rand"
	"encoding/base32"
	"errors"
	"fmt"
	"github.com/lenajeremy/agentman/internal/e2e"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	// Matches the relay's own per-upload cap, with a little slack so a body
	// that is exactly at the limit is not rejected here by an off-by-one.
	maxAttachmentBytes = (4 << 20) + 4096
	// How long a sent image stays readable. The transcript keeps pointing at
	// it after the agent has read it — scroll back tomorrow and tap it and it
	// should still open — so deleting on read is wrong. A week is long enough
	// to be useful and short enough not to accumulate.
	retention = 7 * 24 * time.Hour
	// A second bound, so that a heavy week cannot run away. Roughly five
	// hundred downscaled screenshots.
	maxTotalBytes = 100 << 20
	fetchTimeout  = 30 * time.Second
)

// imageTypes is what may be written, keyed by what the bytes actually are.
var imageTypes = map[string]string{
	"image/png":  ".png",
	"image/jpeg": ".jpg",
	"image/gif":  ".gif",
	"image/webp": ".webp",
}

// Store fetches images from the relay and files them under a directory it
// owns, and keeps the other files sent to agents beside them.
type Store struct {
	dir      string
	files    string
	relayURL string
	tokenMu  sync.Mutex
	token    string
	client   *http.Client
}

// SetToken collects as another account from now on: after the Mac takes a
// new relay identity.
func (s *Store) SetToken(token string) {
	s.tokenMu.Lock()
	s.token = token
	s.tokenMu.Unlock()
}

// New returns a store writing beneath dir, which should be agentman's own
// configuration directory rather than anywhere a project can see.
func New(dir, relayURL, token string) *Store {
	return &Store{
		dir:      filepath.Join(dir, "images"),
		files:    filepath.Join(dir, "files"),
		relayURL: strings.TrimRight(relayURL, "/"),
		token:    token,
		client:   &http.Client{Timeout: fetchTimeout},
	}
}

// Save collects one upload and returns the absolute path it was written to.
//
// The bytes are identified here rather than trusted from the response: the
// relay is a separate process reachable from the internet, and this decides
// what gets written to a developer's disk. A name is generated rather than
// taken from anything the phone sent, so no part of the path is attacker
// chosen.
func (s *Store) Save(ctx context.Context, sessionID, uploadID string) (string, error) {
	if !validUploadID(uploadID) {
		return "", errors.New("attachments: malformed upload id")
	}
	got, err := s.fetch(ctx, uploadID)
	if err != nil {
		return "", err
	}
	if got.kind == e2e.SealedUploadType {
		return "", errors.New("attachments: a sealed image came without its key")
	}
	return s.SaveData(sessionID, got.body)
}

// SaveSealed is Save for an image a phone sealed with key before leaving it
// with the relay. It must arrive sealed, and open: one the relay swapped for
// another, sealed or not, is refused.
func (s *Store) SaveSealed(ctx context.Context, sessionID, uploadID, key string) (string, error) {
	if !validUploadID(uploadID) {
		return "", errors.New("attachments: malformed upload id")
	}
	raw, err := e2e.Decode(key)
	if err != nil || len(raw) != e2e.KeySize {
		return "", errors.New("attachments: malformed image key")
	}
	got, err := s.fetch(ctx, uploadID)
	if err != nil {
		return "", err
	}
	if got.kind != e2e.SealedUploadType {
		return "", errors.New("attachments: an image that was sent sealed arrived unsealed")
	}
	data, err := e2e.OpenBytes(raw, got.body, e2e.UploadAAD)
	if err != nil {
		return "", errors.New("attachments: a sealed image didn't open")
	}
	return s.SaveData(sessionID, data)
}

// SaveData files one image that arrived with a message, from the Mac app
// rather than through the relay, and returns its absolute path. What the
// bytes are is decided here, as for an upload, and the name is generated.
func (s *Store) SaveData(sessionID string, data []byte) (string, error) {
	if len(data) > maxAttachmentBytes {
		return "", errors.New("attachments: that image is too large")
	}
	ext, ok := sniff(data)
	if !ok {
		return "", errors.New("attachments: that upload is not an image")
	}

	dir := filepath.Join(s.dir, sessionDir(sessionID))
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", fmt.Errorf("attachments: could not create the image directory: %w", err)
	}
	name, err := randomName()
	if err != nil {
		return "", err
	}
	path := filepath.Join(dir, name+ext)
	if err := os.WriteFile(path, data, 0o600); err != nil {
		return "", fmt.Errorf("attachments: could not write the image: %w", err)
	}
	return path, nil
}

// MaxFileBytes bounds a file sent to an agent: a long PDF or log, not a
// disk image.
const MaxFileBytes = 10 << 20

// maxTotalFileBytes bounds every file kept, as maxTotalBytes does images.
const maxTotalFileBytes = 200 << 20

// SaveFile keeps a file sent to an agent and returns its absolute path. The
// file keeps its name, made safe to type, so the agent sees what it is; a
// folder of its own with a generated name keeps two of the same name apart.
func (s *Store) SaveFile(sessionID, name string, data []byte) (string, error) {
	if len(data) > MaxFileBytes {
		return "", errors.New("attachments: that file is too large")
	}
	folder, err := randomName()
	if err != nil {
		return "", err
	}
	dir := filepath.Join(s.files, sessionDir(sessionID), folder)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", fmt.Errorf("attachments: could not create the file's folder: %w", err)
	}
	path := filepath.Join(dir, SafeFileName(name))
	if err := os.WriteFile(path, data, 0o600); err != nil {
		return "", fmt.Errorf("attachments: could not write the file: %w", err)
	}
	return path, nil
}

// SafeFileName is a file's name as it can be typed after "@" and read back:
// letters, digits, dots, dashes and underscores, everything else a dash, no
// leading dot, and not too long, its extension kept.
func SafeFileName(name string) string {
	name = filepath.Base(strings.ReplaceAll(name, "\\", "/"))
	var b strings.Builder
	for _, r := range name {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '.', r == '-', r == '_':
			b.WriteRune(r)
		default:
			b.WriteByte('-')
		}
	}
	safe := strings.Trim(b.String(), "-.")
	for strings.Contains(safe, "--") {
		safe = strings.ReplaceAll(safe, "--", "-")
	}
	// "(final).pdf" is "final.pdf", not "final-.pdf".
	safe = strings.ReplaceAll(safe, "-.", ".")
	if safe == "" {
		return "file"
	}
	if len(safe) > 80 {
		ext := filepath.Ext(safe)
		if len(ext) > 16 {
			ext = ""
		}
		safe = strings.TrimRight(safe[:80-len(ext)], "-.") + ext
	}
	return safe
}

// fetched is an upload collected: its bytes, and what the relay kept it
// as.
type fetched struct {
	body []byte
	kind string
}

func (s *Store) fetch(ctx context.Context, uploadID string) (fetched, error) {
	if s.relayURL == "" {
		return fetched{}, errors.New("attachments: this daemon has no relay to collect from")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, s.relayURL+"/upload/"+uploadID, nil)
	if err != nil {
		return fetched{}, err
	}
	s.tokenMu.Lock()
	token := s.token
	s.tokenMu.Unlock()
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := s.client.Do(req)
	if err != nil {
		return fetched{}, fmt.Errorf("attachments: could not reach the relay: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		return fetched{}, errors.New("attachments: that image expired before it could be collected")
	}
	if resp.StatusCode != http.StatusOK {
		return fetched{}, fmt.Errorf("attachments: the relay refused the image (%s)", resp.Status)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, maxAttachmentBytes+1))
	if err != nil {
		return fetched{}, fmt.Errorf("attachments: could not read the image: %w", err)
	}
	if len(data) > maxAttachmentBytes {
		return fetched{}, errors.New("attachments: that image is too large")
	}
	return fetched{body: data, kind: resp.Header.Get("Content-Type")}, nil
}

// Sweep deletes images that are past their welcome, oldest first.
//
// Called at startup as well as on a timer: leave the daemon off for a
// fortnight and it should tidy up the moment it comes back, rather than
// waiting an hour for the first tick.
func (s *Store) Sweep(now time.Time) error {
	if err := s.sweepFiles(now); err != nil {
		return err
	}
	return s.sweepImages(now)
}

// sweepFiles deletes files sent to agents past the week, and the oldest past
// maxTotalFileBytes. Each lives in a folder of its own in its session's.
func (s *Store) sweepFiles(now time.Time) error {
	type file struct {
		path string
		size int64
		age  time.Time
	}
	var kept []file
	var total int64
	sessions, err := os.ReadDir(s.files)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, session := range sessions {
		if !session.IsDir() {
			continue
		}
		sessionPath := filepath.Join(s.files, session.Name())
		folders, _ := os.ReadDir(sessionPath)
		for _, folder := range folders {
			if !folder.IsDir() {
				continue
			}
			folderPath := filepath.Join(sessionPath, folder.Name())
			items, _ := os.ReadDir(folderPath)
			for _, item := range items {
				info, infoErr := item.Info()
				// Plain files only, never through a symlink: this deletes.
				if infoErr != nil || !info.Mode().IsRegular() {
					continue
				}
				path := filepath.Join(folderPath, item.Name())
				if now.Sub(info.ModTime()) > retention {
					_ = os.Remove(path)
					continue
				}
				kept = append(kept, file{path: path, size: info.Size(), age: info.ModTime()})
				total += info.Size()
			}
		}
	}
	sort.Slice(kept, func(i, j int) bool { return kept[i].age.Before(kept[j].age) })
	for _, item := range kept {
		if total <= maxTotalFileBytes {
			break
		}
		if os.Remove(item.path) == nil {
			total -= item.size
		}
	}
	// Emptied folders, then emptied session folders.
	for _, session := range sessions {
		sessionPath := filepath.Join(s.files, session.Name())
		folders, _ := os.ReadDir(sessionPath)
		for _, folder := range folders {
			_ = os.Remove(filepath.Join(sessionPath, folder.Name()))
		}
		_ = os.Remove(sessionPath)
	}
	return nil
}

func (s *Store) sweepImages(now time.Time) error {
	type file struct {
		path string
		size int64
		age  time.Time
	}
	var kept []file
	var total int64

	entries, err := os.ReadDir(s.dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		sub := filepath.Join(s.dir, entry.Name())
		items, readErr := os.ReadDir(sub)
		if readErr != nil {
			continue
		}
		for _, item := range items {
			info, infoErr := item.Info()
			// Only plain files, and never through a symlink: this walks a
			// directory that is deleted from, so it must not be steerable out
			// of the tree it owns.
			if infoErr != nil || !info.Mode().IsRegular() {
				continue
			}
			path := filepath.Join(sub, item.Name())
			if now.Sub(info.ModTime()) > retention {
				_ = os.Remove(path)
				continue
			}
			kept = append(kept, file{path: path, size: info.Size(), age: info.ModTime()})
			total += info.Size()
		}
	}

	sort.Slice(kept, func(i, j int) bool { return kept[i].age.Before(kept[j].age) })
	for _, item := range kept {
		if total <= maxTotalBytes {
			break
		}
		if os.Remove(item.path) == nil {
			total -= item.size
		}
	}

	// A session directory with nothing left in it is litter.
	for _, entry := range entries {
		if entry.IsDir() {
			_ = os.Remove(filepath.Join(s.dir, entry.Name()))
		}
	}
	return nil
}

// sessionDir turns a session id into one safe directory name. Ids carry a
// colon ("claude:<uuid>") and come from an agent rather than from this
// process, so nothing in them is allowed to steer the path.
func sessionDir(sessionID string) string {
	var b strings.Builder
	for _, r := range sessionID {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '-', r == '_':
			b.WriteRune(r)
		default:
			b.WriteByte('-')
		}
	}
	name := strings.Trim(b.String(), "-")
	if name == "" {
		return "session"
	}
	if len(name) > 64 {
		name = name[:64]
	}
	return name
}

var nameEncoding = base32.StdEncoding.WithPadding(base32.NoPadding)

// randomName never begins with a character tmux could read as a flag, because
// the path it becomes is typed into a pane as an argument.
func randomName() (string, error) {
	var raw [10]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", err
	}
	return strings.ToLower(nameEncoding.EncodeToString(raw[:])), nil
}

func validUploadID(id string) bool {
	if len(id) < 16 || len(id) > 64 {
		return false
	}
	for _, r := range id {
		if !(r >= 'A' && r <= 'Z') && !(r >= '2' && r <= '7') {
			return false
		}
	}
	return true
}

func sniff(data []byte) (string, bool) {
	head := data
	if len(head) > 512 {
		head = head[:512]
	}
	ext, ok := imageTypes[http.DetectContentType(head)]
	return ext, ok
}

// Holds reports whether path is an image this store filed for the session:
// the apps show a sent message's images by reading them back.
func (s *Store) Holds(sessionID, path string) bool {
	dir := filepath.Join(s.dir, sessionDir(sessionID)) + string(filepath.Separator)
	clean := filepath.Clean(path)
	return clean == path && strings.HasPrefix(clean, dir) && !strings.Contains(clean[len(dir):], string(filepath.Separator))
}
