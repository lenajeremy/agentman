package manager

import (
	"context"
	"strings"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
)

const sampleDiff = `diff --git a/src/Sheet.tsx b/src/Sheet.tsx
--- a/src/Sheet.tsx
+++ b/src/Sheet.tsx
@@ -1,3 +1,4 @@
+import { ApplePayButton } from "./ApplePayButton";
 import { CardForm } from "./CardForm";
@@ -14,3 +15,3 @@ export function Sheet() {
-  const { total, pay } = useCheckout(cart);
+  const { total, pay, paid } = useCheckout(cart);
`

func TestDiffHunksSplitsAtEachHeader(t *testing.T) {
	hunks := diffHunks(sampleDiff)
	if len(hunks) != 2 {
		t.Fatalf("got %d hunks: %q", len(hunks), hunks)
	}
	if !strings.HasPrefix(hunks[0], "@@ -1,3 +1,4 @@") || !strings.Contains(hunks[0], "ApplePayButton") {
		t.Errorf("first hunk: %q", hunks[0])
	}
	if !strings.HasPrefix(hunks[1], "@@ -14,3") || strings.HasSuffix(hunks[1], "\n") {
		t.Errorf("second hunk: %q", hunks[1])
	}
	if diffHunks("no hunks here") != nil {
		t.Error("a diff without hunks has none")
	}
}

func TestParseChangeTitlesReadsNumberedLines(t *testing.T) {
	reply := "1. Brings in the Apple Pay button.\n\nnoise\n3. Out of range\n2. \"Knows when payment went through\""
	got := parseChangeTitles(reply, 2)
	want := []string{"Brings in the Apple Pay button", "Knows when payment went through"}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("title %d: got %q, want %q", i+1, got[i], want[i])
		}
	}
	if missing := parseChangeTitles("2. Second only", 2); missing[0] != "" || missing[1] != "Second only" {
		t.Errorf("a skipped number stays empty: %q", missing)
	}
}

func TestChangeTitlesInputNumbersAndCuts(t *testing.T) {
	long := "@@ -1 +1 @@\n" + strings.Repeat("+x\n", 100)
	input := changeTitlesInput("a.go", []string{"@@ -1 +1 @@\n-a\n+b", long})
	if !strings.Contains(input, "File: a.go") || !strings.Contains(input, "Change 1:") || !strings.Contains(input, "Change 2:") {
		t.Errorf("input: %q", input)
	}
	if strings.Count(input, "+x") > maxChangeHunkLines {
		t.Error("a long change is cut")
	}
}

func TestChangeTitlesRefusesPrivateFiles(t *testing.T) {
	m := &Manager{}
	for _, path := range []string{".env", "config/.env.local", "deploy/credentials.json", "certs/server.key"} {
		event := m.changeTitles(context.Background(), protocol.Request{Path: path, Text: sampleDiff})
		if event.Type != protocol.EvtError {
			t.Errorf("%s: got %s, want an error", path, event.Type)
		}
	}
}
