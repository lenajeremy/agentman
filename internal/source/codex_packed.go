package source

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/klauspost/compress/zstd"

	"github.com/lenajeremy/agentman/internal/jsonl"
)

// packedSuffix ends the name of a rollout Codex compressed. It does so with
// conversations nobody has gone back to for a while, deletes the original,
// and writes it out again when one is resumed.
const packedSuffix = ".zst"

// openTranscript opens a transcript to be read from its start, unpacking it
// on the way if it is compressed.
func openTranscript(path string) (io.ReadCloser, error) {
	file, err := os.Open(path)
	if err != nil || !strings.HasSuffix(path, packedSuffix) {
		return file, err
	}
	unpacked, err := zstd.NewReader(file, zstd.WithDecoderConcurrency(1))
	if err != nil {
		file.Close()
		return nil, err
	}
	return &unpackingFile{unpacked, file}, nil
}

type unpackingFile struct {
	*zstd.Decoder
	file *os.File
}

func (f *unpackingFile) Close() error {
	f.Decoder.Close()
	return f.file.Close()
}

// collectRollout reads a page of a rollout, compressed or not. The rollout
// may have been compressed, or written out again, since it was listed.
func (s *CodexSource) collectRollout(ctx context.Context, path string, opts jsonl.BackwardOptions) (jsonl.BackwardResult, error) {
	if _, err := os.Stat(path); errors.Is(err, fs.ErrNotExist) {
		other, packed := strings.CutSuffix(path, packedSuffix)
		if !packed {
			other = path + packedSuffix
		}
		if _, err := os.Stat(other); err == nil {
			path = other
		}
	}
	if !strings.HasSuffix(path, packedSuffix) {
		return jsonl.CollectBackwardContext(ctx, path, opts)
	}
	log, err := s.unpacked.open(path)
	if err != nil {
		return jsonl.BackwardResult{NextCursor: jsonl.NoCursor}, err
	}
	defer s.unpacked.release(log)
	return jsonl.CollectBackwardIn(ctx, log.file, log.length, path, opts)
}

const (
	// unpackedKept is how many unpacked rollouts wait for their next page.
	unpackedKept = 2
	// unpackedFor is how long one waits.
	unpackedFor = 2 * time.Minute
)

// unpackedLogs unpacks compressed rollouts for paging, which reads them from
// the end. Each is unpacked into a file that is deleted at once and read
// through its open handle, so nothing stays on disk, whatever happens to
// Agentman.
type unpackedLogs struct {
	mu   sync.Mutex
	logs []*unpackedLog // the last used last
}

type unpackedLog struct {
	path   string
	size   int64
	mod    time.Time
	once   sync.Once
	file   *os.File
	length int64
	err    error
	// users counts the pages being read, and held says it is still in logs:
	// the file is closed when neither is so. used is when a page last ended.
	users int
	held  bool
	used  time.Time
}

// open returns path unpacked. Every log it returns must be released.
func (u *unpackedLogs) open(path string) (*unpackedLog, error) {
	info, err := os.Stat(path)
	if err != nil {
		return nil, err
	}
	u.mu.Lock()
	var log *unpackedLog
	for i, known := range u.logs {
		if known.path == path && known.size == info.Size() && known.mod.Equal(info.ModTime()) {
			log = known
			u.logs = append(u.logs[:i], u.logs[i+1:]...)
			break
		}
	}
	if log == nil {
		log = &unpackedLog{path: path, size: info.Size(), mod: info.ModTime(), held: true}
	}
	u.logs = append(u.logs, log)
	log.users++
	for len(u.logs) > unpackedKept {
		u.drop(0)
	}
	u.mu.Unlock()

	log.once.Do(func() { log.file, log.length, log.err = unpack(path) })
	if log.err != nil {
		// Not kept: the next page tries again.
		u.mu.Lock()
		for i, known := range u.logs {
			if known == log {
				u.drop(i)
				break
			}
		}
		u.mu.Unlock()
		u.release(log)
		return nil, log.err
	}
	return log, nil
}

// drop takes a log out of those kept. The caller holds mu.
func (u *unpackedLogs) drop(i int) {
	log := u.logs[i]
	u.logs = append(u.logs[:i], u.logs[i+1:]...)
	log.held = false
	log.closeUnused()
}

func (u *unpackedLogs) release(log *unpackedLog) {
	u.mu.Lock()
	defer u.mu.Unlock()
	log.users--
	log.used = time.Now()
	log.closeUnused()
	if log.held && log.users == 0 {
		time.AfterFunc(unpackedFor, func() { u.expire(log) })
	}
}

// expire drops a log no page has been read from for a while.
func (u *unpackedLogs) expire(log *unpackedLog) {
	u.mu.Lock()
	defer u.mu.Unlock()
	if log.users > 0 || time.Since(log.used) < unpackedFor {
		return
	}
	for i, known := range u.logs {
		if known == log {
			u.drop(i)
			return
		}
	}
}

// closeUnused closes the file once nothing needs it. The caller holds mu.
func (l *unpackedLog) closeUnused() {
	if !l.held && l.users == 0 && l.file != nil {
		l.file.Close()
		l.file = nil
	}
}

// unpack writes what path holds to a file that has no name any more.
func unpack(path string) (*os.File, int64, error) {
	from, err := openTranscript(path)
	if err != nil {
		return nil, 0, err
	}
	defer from.Close()
	to, err := os.CreateTemp("", "agentman-rollout-*")
	if err != nil {
		return nil, 0, err
	}
	os.Remove(to.Name())
	length, err := io.Copy(to, from)
	if err != nil {
		to.Close()
		return nil, 0, err
	}
	return to, length, nil
}
