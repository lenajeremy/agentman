package limits

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestLimitsDiskCachePreservesAnswerGoodAnd429Cooldown(t *testing.T) {
	withClaudeOnPath(t)
	cachePath := filepath.Join(t.TempDir(), "limits-cache.json")
	now := time.Date(2026, 12, 15, 12, 0, 0, 0, time.UTC)

	stub := &stubClaude{answer: decodeUsage(t, sampleUsage)}
	auth := claudeAuthStatus{LoggedIn: true, AuthMethod: "claude.ai", SubscriptionType: "max", PlanTier: "max_5x", OrgID: "org-1"}
	r1 := NewReader(t.TempDir(), WithCache(cachePath))
	r1.claude = stub.ask
	r1.claudeAuth = func(context.Context) (claudeAuthStatus, error) { return auth, nil }
	r1.now = func() time.Time { return now }

	first := r1.Read(context.Background(), false)
	if len(first.Agents) != 1 || first.Agents[0].Plan != "Max 5x" || len(first.Agents[0].Windows) != 5 {
		t.Fatalf("first = %+v", first)
	}

	// Simulate a restart within `keep`: cached answer is returned without asking Claude again.
	stub2 := &stubClaude{answer: decodeUsage(t, sampleUsage)}
	r2 := NewReader(t.TempDir(), WithCache(cachePath))
	r2.claude = stub2.ask
	r2.claudeAuth = func(context.Context) (claudeAuthStatus, error) { return auth, nil }
	r2.now = func() time.Time { return now.Add(30 * time.Second) }

	cached := r2.Read(context.Background(), false)
	if stub2.asks.Load() != 0 {
		t.Fatalf("expected 0 live asks within keep window after restart, got %d", stub2.asks.Load())
	}
	if len(cached.Agents) != 1 || cached.Agents[0].Plan != "Max 5x" || len(cached.Agents[0].Windows) != 5 {
		t.Fatalf("cached = %+v", cached)
	}

	// Trigger a 429 on r2, then simulate another restart: cooldown & last good windows survive.
	sub := "max"
	stub2.answer = claudeUsage{SubscriptionType: &sub, RateLimitsAvailable: true, RateLimits: nil, HTTPStatus: 429, RetryAfter: 30 * time.Minute}
	r2.now = func() time.Time { return now.Add(keep + time.Second) }
	throttled := r2.Read(context.Background(), true)
	if len(throttled.Agents) != 1 || len(throttled.Agents[0].Windows) != 5 || !strings.Contains(throttled.Agents[0].Problem, "30m") {
		t.Fatalf("throttled = %+v", throttled)
	}

	stub3 := &stubClaude{answer: decodeUsage(t, sampleUsage)}
	r3 := NewReader(t.TempDir(), WithCache(cachePath))
	r3.claude = stub3.ask
	r3.claudeAuth = func(context.Context) (claudeAuthStatus, error) { return auth, nil }
	r3.now = func() time.Time { return now.Add(keep + 5*time.Minute) }
	afterRestart := r3.Read(context.Background(), true)
	if stub3.asks.Load() != 0 {
		t.Fatalf("expected 0 live Claude asks during persisted 429 cooldown, got %d", stub3.asks.Load())
	}
	if len(afterRestart.Agents) != 1 || len(afterRestart.Agents[0].Windows) != 5 || !strings.Contains(afterRestart.Agents[0].Problem, "25m") {
		t.Fatalf("afterRestart = %+v", afterRestart)
	}
}

func TestAntigravityCachesTierAndBinaryVersion(t *testing.T) {
	binary, noted := fakeAgy(t, "1.5.1", sampleAgyUsage)
	t.Setenv("PATH", filepath.Dir(binary))

	var tierAsks atomic.Int32
	now := time.Date(2026, 12, 15, 12, 0, 0, 0, time.UTC)
	r := NewReader(t.TempDir())
	r.antigravityTier = func(context.Context) (agyTier, error) {
		tierAsks.Add(1)
		return agyTier{Name: "Google AI Ultra", ID: "g1-ultra-lite-tier"}, nil
	}
	r.now = func() time.Time { return now }

	first := r.Read(context.Background(), false)
	if len(first.Agents) != 1 || first.Agents[0].Plan != "Ultra" || tierAsks.Load() != 1 {
		t.Fatalf("first = %+v tierAsks=%d", first, tierAsks.Load())
	}

	// Second non-forced read after keep (2m) skips both --version and agy acp tier.
	now = now.Add(keep + time.Second)
	second := r.Read(context.Background(), false)
	if len(second.Agents) != 1 || second.Agents[0].Plan != "Ultra" || tierAsks.Load() != 1 {
		t.Fatalf("second = %+v tierAsks=%d (expected cached tier)", second, tierAsks.Load())
	}
	data, err := os.ReadFile(noted)
	if err != nil {
		t.Fatal(err)
	}
	if count := strings.Count(string(data), "--version"); count != 1 {
		t.Fatalf("--version called %d times, want 1:\n%s", count, data)
	}

	// Forced refresh re-checks the tier.
	now = now.Add(soonest + time.Second)
	third := r.Read(context.Background(), true)
	if len(third.Agents) != 1 || third.Agents[0].Plan != "Ultra" || tierAsks.Load() != 2 {
		t.Fatalf("third = %+v tierAsks=%d (expected forced tier refresh)", third, tierAsks.Load())
	}
}
