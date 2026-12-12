import assert from "node:assert/strict";
import test from "node:test";

import { fileChanges } from "./changes.ts";
import { decodeDaemonEvent } from "./protocol.ts";
import {
  composeQuotedMessage,
  composeReviewNotesPrompt,
  computeReviewBreakdown,
  findHunkIndexForLine,
  formatLocationPill,
  groupChangesByCategory,
  harnessIconKind,
  harnessLabel,
  headerDisplayCounts,
  hiddenCategoryFileCount,
  localFallbackGuide,
  parseQuotedMessage,
  resolveChangeCategory,
  splitNarrativeLinks,
  visibleGuideChanges,
} from "./review-guide.ts";

test("classifies code, tests, and generated changes and computes totals", () => {
  const changes = [
    { path: "internal/daemon/handoff.go", status: "M", added: 58, removed: 8 },
    { path: "internal/protocol/review.go", status: "M", added: 22, removed: 4 },
    { path: "internal/daemon/handoff_test.go", status: "M", added: 62, removed: 4 },
    { path: "mobile/package-lock.json", status: "M", added: 120, removed: 30 },
    { path: "desktop/AgentmanTests/GuidedReviewTests.swift", status: "A", added: 90, removed: 0 },
    { path: "proto/types.pb.go", status: "M", category: "generated" as const, added: 14, removed: 2 },
  ];

  assert.equal(resolveChangeCategory(changes[0]), "code");
  assert.equal(resolveChangeCategory(changes[1]), "code");
  assert.equal(resolveChangeCategory(changes[2]), "tests");
  assert.equal(resolveChangeCategory(changes[3]), "generated");
  assert.equal(resolveChangeCategory(changes[4]), "tests");
  assert.equal(resolveChangeCategory(changes[5]), "generated");

  const stats = computeReviewBreakdown(changes);
  assert.deepEqual(stats.code, { files: 2, added: 80, removed: 12 });
  assert.deepEqual(stats.tests, { files: 2, added: 152, removed: 4 });
  assert.deepEqual(stats.generated, { files: 2, added: 134, removed: 32 });
  assert.deepEqual(stats.total, { files: 6, added: 366, removed: 48 });

  assert.deepEqual(headerDisplayCounts(changes, false), { added: 80, removed: 12, approximate: true });
  assert.deepEqual(headerDisplayCounts(changes, true), { added: 366, removed: 48, approximate: false });

  assert.equal(hiddenCategoryFileCount(changes, false, false), 4);
  assert.equal(hiddenCategoryFileCount(changes, true, false), 2);
  assert.equal(visibleGuideChanges(changes, false, false).length, 2);
  assert.equal(visibleGuideChanges(changes, true, true).length, 6);

  const grouped = groupChangesByCategory(changes, "handoff");
  assert.equal(grouped.code.length, 1);
  assert.equal(grouped.tests.length, 1);
  assert.equal(grouped.generated.length, 0);
});

test("splits chapter narrative links cleanly without overlap", () => {
  const summary =
    "Picking another model doesn't open a modal. On your next send, it sends only unseen turns and trims long threads to 4,000 tokens.";
  const links = [
    { text: "only unseen turns", path: "internal/daemon/handoff.go", startLine: 91 },
    { text: "4,000 tokens", path: "internal/daemon/handoff.go", startLine: 143, endLine: 151, highlight: "4000" },
  ];
  const segments = splitNarrativeLinks(summary, links);
  assert.equal(segments.length, 5);
  assert.equal(segments[1].kind, "link");
  if (segments[1].kind === "link") {
    assert.equal(segments[1].text, "only unseen turns");
    assert.equal(segments[1].primary, true);
  }
  assert.equal(segments[3].kind, "link");
  if (segments[3].kind === "link") {
    assert.equal(segments[3].text, "4,000 tokens");
    assert.equal(segments[3].primary, false);
  }
});

test("formats queued review notes and round-trips quoted chat messages", () => {
  const one = composeReviewNotesPrompt([
    { id: "1", path: "internal/daemon/handoff.go", startLine: 94, endLine: 96, text: "Scale the token budget." },
  ]);
  assert.equal(one, "Regarding `internal/daemon/handoff.go:94-96`:\nScale the token budget.");

  const two = composeReviewNotesPrompt([
    { id: "1", path: "internal/daemon/handoff.go", startLine: 94, endLine: 96, text: "Scale budget." },
    { id: "2", path: "desktop/Agentman/Views/AgentThreadView.swift", startLine: 185, endLine: 185, text: "Add hint." },
  ]);
  assert.match(two, /^Please address these review notes:/);
  assert.match(two, /1\. `internal\/daemon\/handoff\.go:94-96`: Scale budget\./);
  assert.match(two, /2\. `desktop\/Agentman\/Views\/AgentThreadView\.swift:185`: Add hint\./);

  const quoted = composeQuotedMessage(
    { path: "internal/daemon/handoff.go", startLine: 143, endLine: 151 },
    "Use 15% of context window.",
  );
  const parsed = parseQuotedMessage(quoted);
  assert.deepEqual(parsed, {
    path: "internal/daemon/handoff.go",
    startLine: 143,
    endLine: 151,
    body: "Use 15% of context window.",
  });
  assert.equal(formatLocationPill("internal/daemon/handoff.go", 143, 151), "handoff.go :143–151");
});

test("builds deterministic fallback guide and locates spotlight hunks", () => {
  const guide = localFallbackGuide(
    [
      { path: "internal/daemon/handoff.go", status: "M", added: 58, removed: 8 },
      { path: "internal/daemon/session.go", status: "M", added: 20, removed: 4 },
      { path: "internal/daemon/handoff_test.go", status: "M", added: 30, removed: 0 },
    ],
    "uncommitted",
  );
  assert.equal(guide.source, "fallback");
  assert.equal(guide.codeFiles, 2);
  assert.equal(guide.testFiles, 1);
  assert.equal(guide.chapters.length, 1);
  assert.deepEqual(guide.chapters[0].files, ["internal/daemon/handoff.go", "internal/daemon/session.go"]);

  const diff = [
    "@@ -10,3 +10,5 @@",
    " line 10",
    "+added 11",
    "+added 12",
    "@@ -140,3 +142,5 @@",
    " const max = 4000",
    "+if budget <= 0 {",
    "+  budget = max",
  ].join("\n");
  const hunks = fileChanges(diff);
  assert.equal(findHunkIndexForLine(hunks, 143, 145), 1);
  assert.equal(findHunkIndexForLine(hunks, 11, 12), 0);
});

test("decodes review_guide v2, formattingHidden, and subscription-backed manager_settings events", () => {
  const guideEvt = decodeDaemonEvent({
    type: "review_guide",
    sessionId: "claude:1",
    reviewGuide: {
      headline: "Models now switch inside the same chat",
      intent: "Switch providers mid-thread without starting a second chat.",
      diffHash: "abc123",
      generatedAt: 1700000000000,
      source: "ai",
      codeFiles: 2,
      testFiles: 1,
      generatedFiles: 0,
      codeAdded: 78,
      codeRemoved: 12,
      testAdded: 30,
      testRemoved: 0,
      genAdded: 0,
      genRemoved: 0,
      formattingHidden: 14,
      chapters: [
        {
          id: "ch-1",
          index: 1,
          role: "core",
          title: "Waits until you send to hand off",
          summary: "Sends only unseen turns.",
          mechanism: "BuildDeltaHandoff reads the cursor and trims history to 4,000 tokens.",
          watchOut: {
            text: "Budget is hardcoded to 4000.",
            path: "internal/daemon/handoff.go",
            startLine: 143,
            endLine: 145,
            code: "4000",
          },
          links: [{ text: "only unseen turns", path: "internal/daemon/handoff.go", startLine: 91 }],
          files: ["internal/daemon/handoff.go"],
          fileHunks: {
            "internal/daemon/handoff.go": [{ startLine: 91, endLine: 98, label: "delta cursor" }],
          },
        },
      ],
    },
  });
  assert.ok(guideEvt);
  assert.equal(guideEvt.type, "review_guide");
  assert.equal(guideEvt.reviewGuide?.intent, "Switch providers mid-thread without starting a second chat.");
  assert.equal(guideEvt.reviewGuide?.formattingHidden, 14);
  assert.equal(guideEvt.reviewGuide?.chapters.length, 1);
  assert.equal(guideEvt.reviewGuide?.chapters[0].watchOut?.code, "4000");
  assert.equal(guideEvt.reviewGuide?.chapters[0].fileHunks?.["internal/daemon/handoff.go"]?.[0].label, "delta cursor");

  const diffEvt = decodeDaemonEvent({
    type: "workspace",
    workspace: {
      kind: "diff",
      sessionId: "claude:1",
      path: "internal/daemon/handoff.go",
      diff: "@@ -1,1 +1,1 @@\n-old\n+new\n",
      formattingHidden: 12,
    },
  });
  assert.ok(diffEvt);
  assert.equal(diffEvt.workspace?.formattingHidden, 12);

  const settingsEvt = decodeDaemonEvent({
    type: "manager_settings",
    managerSettings: {
      chatModel: "claude-sonnet-5-5",
      briefModel: "claude-haiku-5-5",
      effort: "medium",
      briefs: true,
      autoApprove: false,
      style: "calm",
      instructions: "",
      keySet: true,
      subscription: "agy",
      activeSubscription: "agy",
      subscriptions: [
        { id: "claude", name: "Claude Code", available: true },
        { id: "agy", name: "Antigravity", available: true },
        { id: "gemini", name: "Gemini CLI", available: false },
      ],
    },
    managerStatus: { state: "idle", keySet: true, activeSubscription: "agy" },
  });
  assert.ok(settingsEvt);
  assert.equal(settingsEvt.managerSettings?.activeSubscription, "agy");
  assert.equal(settingsEvt.managerSettings?.subscriptions?.length, 3);
  assert.equal(harnessIconKind("agy"), "antigravity");
  assert.equal(
    harnessLabel("agy", "agy", settingsEvt.managerSettings?.subscriptions),
    "Antigravity",
  );
});
