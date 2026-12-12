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
					"intent": "Add bounded 4s timeouts and retry queues to webhooks",
					"chapters": [
						{
							"role": "consequence",
							"title": "Retry worker updates",
							"summary": "Workers now pass retry counts when requeueing failed webhooks.",
							"files": ["src/webhooks/worker.ts"]
						},
						{
							"role": "core",
							"title": "Bounded timeout and re-queueing",
							"summary": "Outbound webhooks now time out instead of blocking the worker.",
							"mechanism": "dispatchWebhook enforces a 4s timeout and re-queue failed deliveries onto the retry queue.",
							"watchOut": {
								"text": "Timeout defaults to 4s when config is zero — zero cannot disable timeouts.",
								"path": "src/webhooks/dispatch.ts",
								"startLine": 12,
								"endLine": 12,
								"code": "TIMEOUT = 4000"
							},
							"files": ["src/webhooks/dispatch.ts", "src/does-not-exist.ts"],
							"fileHunks": [
								{"path": "src/webhooks/dispatch.ts", "startLine": 10, "endLine": 18, "label": "Timeout setup"}
							],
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
		{Path: "src/webhooks/extra.ts", Status: " M", Category: protocol.ChangeCategoryCode, Added: 12, Removed: 2, Diff: "@@ -1,2 +1,4 @@\n+retryCount?: number\n"},
		{Path: "src/webhooks/dispatch.test.ts", Status: "??", Category: protocol.ChangeCategoryTests, Added: 80, Removed: 0},
		{Path: "package-lock.json", Status: " M", Category: protocol.ChangeCategoryGenerated, Added: 200, Removed: 50},
	}

	in := protocol.ReviewGuideInput{
		DiffHash:         "hash-1",
		Scope:            "uncommitted",
		Intent:           "Add timeouts and retries to webhooks",
		AgentSummary:     "Added 4s timeout and retry queue.",
		FormattingHidden: 6,
		Files:            files,
	}

	guide, err := m.WriteReviewGuide(context.Background(), in)
	if err != nil {
		t.Fatalf("WriteReviewGuide: %v", err)
	}
	if calls != 1 {
		t.Fatalf("calls = %d, want 1", calls)
	}
	if guide.Headline != "Replace sync webhook calls with bounded retries" {
		t.Fatalf("headline = %q", guide.Headline)
	}
	if guide.Intent != "Add bounded 4s timeouts and retry queues to webhooks" {
		t.Fatalf("intent = %q", guide.Intent)
	}
	if guide.CodeFiles != 3 || guide.TestFiles != 1 || guide.GeneratedFiles != 1 {
		t.Fatalf("counts = code:%d tests:%d gen:%d", guide.CodeFiles, guide.TestFiles, guide.GeneratedFiles)
	}
	if guide.CodeAdded != 70 || guide.CodeRemoved != 16 || guide.TestAdded != 80 || guide.GenAdded != 200 || guide.FormattingHidden != 6 {
		t.Fatalf("line totals wrong: %+v", guide)
	}
	if len(guide.Chapters) != 2 {
		t.Fatalf("chapters = %d, want 2", len(guide.Chapters))
	}
	// Core chapter is ordered before consequence chapter regardless of model output order.
	ch := guide.Chapters[0]
	if ch.Role != protocol.ReviewRoleCore || guide.Chapters[1].Role != protocol.ReviewRoleConsequence {
		t.Fatalf("chapter roles = [%s, %s]", ch.Role, guide.Chapters[1].Role)
	}
	// Hallucinated file dropped from ch-1; omitted code file extra.ts appended so all code files are covered.
	if len(ch.Files) != 1 || ch.Files[0] != "src/webhooks/dispatch.ts" {
		t.Fatalf("chapter 1 files = %v", ch.Files)
	}
	if len(guide.Chapters[1].Files) != 2 || guide.Chapters[1].Files[1] != "src/webhooks/extra.ts" {
		t.Fatalf("chapter 2 files = %v", guide.Chapters[1].Files)
	}
	// Watch-out & hunk scope preserved and validated.
	if ch.WatchOut == nil || ch.WatchOut.Path != "src/webhooks/dispatch.ts" || ch.WatchOut.StartLine != 12 || ch.WatchOut.Code != "TIMEOUT = 4000" {
		t.Fatalf("watchOut = %+v", ch.WatchOut)
	}
	if len(ch.FileHunks["src/webhooks/dispatch.ts"]) != 1 || ch.FileHunks["src/webhooks/dispatch.ts"][0].StartLine != 10 {
		t.Fatalf("fileHunks = %+v", ch.FileHunks)
	}
	// Only the two valid links matching mechanism/summary + real paths remain.
	if len(ch.Links) != 2 || ch.Links[0].Text != "4s" || ch.Links[0].Highlight != "4000" || ch.Links[1].Text != "re-queue failed deliveries" {
		t.Fatalf("chapter links = %+v", ch.Links)
	}

	// Second call with same hash hits cache without calling the model again.
	cached, err := m.WriteReviewGuide(context.Background(), in)
	if err != nil {
		t.Fatalf("cached WriteReviewGuide: %v", err)
	}
	if calls != 1 || cached.Headline != guide.Headline {
		t.Fatalf("expected cache hit; calls=%d", calls)
	}

	// Force=true bypasses cache.
	in.Force = true
	if _, err := m.WriteReviewGuide(context.Background(), in); err != nil {
		t.Fatalf("forced WriteReviewGuide: %v", err)
	}
	if calls != 2 {
		t.Fatalf("calls after force = %d, want 2", calls)
	}
}
