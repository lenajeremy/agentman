package limits

import (
	"encoding/json"
	"os"
	"path/filepath"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

const limitsCacheVersion = 1

// limitsDiskCache persists only non-secret display numbers (windows, plan
// badges, timestamps, and Claude's 429 backoff) across daemon restarts so a
// restart does not lose last-known limits or hammer rate-limited endpoints.
// No credential or token is ever written.
type limitsDiskCache struct {
	Version          int                                    `json:"version"`
	Answer           protocol.Limits                        `json:"answer"`
	ReadAt           time.Time                              `json:"readAt"`
	Good             map[protocol.Kind]protocol.AgentLimits `json:"good,omitempty"`
	ClaudeRetryAfter time.Time                              `json:"claudeRetryAfter,omitempty"`
	ClaudeAuthKey    string                                 `json:"claudeAuthKey,omitempty"`
	AgyTier          agyTier                                `json:"agyTier,omitempty"`
	AgyTierAt        time.Time                              `json:"agyTierAt,omitempty"`
}

func (r *Reader) loadCache() {
	if r.cachePath == "" {
		return
	}
	data, err := os.ReadFile(r.cachePath)
	if err != nil {
		return
	}
	var c limitsDiskCache
	if err := json.Unmarshal(data, &c); err != nil || c.Version != limitsCacheVersion {
		return
	}
	r.answer = c.Answer
	r.read = c.ReadAt
	if c.Good != nil {
		r.good = c.Good
	}
	r.claudeRetryAfter = c.ClaudeRetryAfter
	r.claudeAuthKey = c.ClaudeAuthKey
	r.agyTier = c.AgyTier
	r.agyTierAt = c.AgyTierAt
}

// snapshotCacheLocked copies cacheable fields; call with r.mu held.
func (r *Reader) snapshotCacheLocked() limitsDiskCache {
	good := make(map[protocol.Kind]protocol.AgentLimits, len(r.good))
	for k, v := range r.good {
		good[k] = v
	}
	return limitsDiskCache{
		Version:          limitsCacheVersion,
		Answer:           r.answer,
		ReadAt:           r.read,
		Good:             good,
		ClaudeRetryAfter: r.claudeRetryAfter,
		ClaudeAuthKey:    r.claudeAuthKey,
		AgyTier:          r.agyTier,
		AgyTierAt:        r.agyTierAt,
	}
}

func writeLimitsCache(path string, snap limitsDiskCache) {
	if path == "" {
		return
	}
	data, err := json.Marshal(snap)
	if err != nil {
		return
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), "limits-cache-*.tmp")
	if err != nil {
		return
	}
	tmpName := tmp.Name()
	if _, err := tmp.Write(data); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return
	}
	_ = os.Chmod(tmpName, 0o600)
	if err := os.Rename(tmpName, path); err != nil {
		_ = os.Remove(tmpName)
	}
}
