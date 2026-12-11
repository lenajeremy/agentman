package manager

import (
	"context"
	"testing"

	"github.com/anthropics/anthropic-sdk-go"

	"github.com/lenajeremy/agentman/internal/protocol"
)

func TestWriteReviewGuideCachesSanitizesAndCoversAllCodeFiles(t *testing.T) {
	calls := 0
	m, err := New(Config{
		Dir:     t.TempDir(),
		Secrets: &memorySecrets{values: map[string]string{}},
		Agents:  &fakeAgents{},
		DetectSubscriptions: func() []protocol.SubscriptionOption {
			return []protocol.SubscriptionOption{{ID: subClaude, Name: "Claude Code", Available: true}}
		},
		NewSubscriptionModel: func(sub string) Model {
			return modelFunc(func(ctx context.Context, params anthropic.BetaMessageNewParams, onText func(string)) (*anthropic.BetaMessage, error) {
				calls++
				payload := "```json\n" + `{
					"headline": "Replace sync webhook calls with bounded retries.",
					"chapters": [
						{
							"title": "Bounded timeout and re-queueing",
							"summary": "Outbound webhooks now time out after 4s and re-queue failed deliveries.",
							"files": ["src/webhooks/dispatch.ts", "src/does-not-exist.ts"],
							"links": [
								{"text": "4s", "path": "src/webhooks/dispatch.ts", "startLine": 12, "endLine": 15, "highlight": "4000"},
								{"text": "re-queue failed deliveries", "path": "src/webhooks/dispatch.ts", "startLine": 28, "endLine": 35},
								{"text": "not in summary", "path": "src/webhooks/dispatch.ts", "startLine": 1, "endLine": 2},
								{"text": "Outbound webhooks", "path": "src/does-not-exist.ts", "startLine": 1, "endLine": 2}
							]
						}
					]
				}` + "\n```"
				return buildBetaMessage(string(params.Model), payload, nil)
			})
		},
	})
	if err != nil {
		t.Fatalf("New: %v", err)
	}

	files := []protocol.ReviewGuideFile{
		{Path: "src/webhooks/dispatch.ts", Status: " M", Category: protocol.ChangeCategoryCode, Added: 40, Removed: 10, Diff: "@@ -10,4 +10,8 @@\n+const TIMEOUT = 4000\n"},
		{Path: "src/webhooks/worker.ts", Status: " M", Category: protocol.ChangeCategoryCode, Added: 18, Removed: 4, Diff: "@@ -1,2 +1,5 @@\n+retry()\n"},
		{Path: "src/webhooks/dispatch.test.ts", Status: "??", Category: protocol.ChangeCategoryTests, Added: 80, Removed: 0},
		{Path: "package-lock.json", Status: " M", Category: protocol.ChangeCategoryGenerated, Added: 200, Removed: 50},
	}

	guide, err := m.WriteReviewGuide(context.Background(), "hash-1", "uncommitted", "", files, false)
	if err != nil {
		t.Fatalf("WriteReviewGuide: %v", err)
	}
	if calls != 1 {
		t.Fatalf("calls = %d, want 1", calls)
	}
	if guide.Headline != "Replace sync webhook calls with bounded retries" {
		t.Fatalf("headline = %q", guide.Headline)
	}
	if guide.CodeFiles != 2 || guide.TestFiles != 1 || guide.GeneratedFiles != 1 {
		t.Fatalf("counts = code:%d tests:%d gen:%d", guide.CodeFiles, guide.TestFiles, guide.GeneratedFiles)
	}
	if guide.CodeAdded != 58 || guide.CodeRemoved != 14 || guide.TestAdded != 80 || guide.GenAdded != 200 {
		t.Fatalf("line totals wrong: %+v", guide)
	}
	if len(guide.Chapters) != 1 {
		t.Fatalf("chapters = %d, want 1", len(guide.Chapters))
	}
	ch := guide.Chapters[0]
	// Hallucinated file dropped; omitted code file worker.ts appended automatically.
	if len(ch.Files) != 2 || ch.Files[0] != "src/webhooks/dispatch.ts" || ch.Files[1] != "src/webhooks/worker.ts" {
		t.Fatalf("chapter files = %v", ch.Files)
	}
	// Only the two valid links matching summary + real paths remain.
	if len(ch.Links) != 2 || ch.Links[0].Text != "4s" || ch.Links[0].Highlight != "4000" || ch.Links[1].Text != "re-queue failed deliveries" {
		t.Fatalf("chapter links = %+v", ch.Links)
	}

	// Second call with same hash hits cache without calling the model again.
	cached, err := m.WriteReviewGuide(context.Background(), "hash-1", "uncommitted", "", files, false)
	if err != nil {
		t.Fatalf("cached WriteReviewGuide: %v", err)
	}
	if calls != 1 || cached.Headline != guide.Headline {
		t.Fatalf("expected cache hit; calls=%d", calls)
	}

	// Force=true bypasses cache.
	if _, err := m.WriteReviewGuide(context.Background(), "hash-1", "uncommitted", "", files, true); err != nil {
		t.Fatalf("forced WriteReviewGuide: %v", err)
	}
	if calls != 2 {
		t.Fatalf("calls after force = %d, want 2", calls)
	}
}
