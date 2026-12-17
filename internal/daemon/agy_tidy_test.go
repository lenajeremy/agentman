package daemon

import (
	"context"
	"fmt"
	"slices"
	"strings"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// The conversations Agentman's runs left are deleted a batch at a time, only
// those whose usage was kept, and no more once Usage's totals go down.
func TestTidyingDeletesOnlyWhatWasKeptAndStopsWhenUsageDrops(t *testing.T) {
	var ids []string
	for i := range 250 {
		ids = append(ids, fmt.Sprintf("id-%03d", i))
	}
	tokens := map[string]protocol.Tokens{"gemini-3.8-flash": {Input: 1000}}
	totals := func(context.Context) map[string]protocol.Tokens { return tokens }

	var deleted []string
	var batches int
	keepAllBut := func(skip string) func(context.Context, ...string) ([]string, error) {
		return func(_ context.Context, ids ...string) ([]string, error) {
			return slices.DeleteFunc(slices.Clone(ids), func(id string) bool { return id == skip }), nil
		}
	}
	forget := func(_ context.Context, ids []string) error {
		batches++
		deleted = append(deleted, ids...)
		return nil
	}
	n, err := tidyAgy(context.Background(), ids, keepAllBut("id-007"), forget, totals)
	if err != nil || n != 249 || batches != 3 || slices.Contains(deleted, "id-007") || len(deleted) != 249 {
		t.Fatalf("deleted %d in %d batches, %v; want all but the one not kept, 100 at a time", n, batches, err)
	}

	deleted, batches = nil, 0
	forgetAndLose := func(ctx context.Context, ids []string) error {
		tokens = map[string]protocol.Tokens{"gemini-3.8-flash": {Input: 999}}
		return forget(ctx, ids)
	}
	tokens = map[string]protocol.Tokens{"gemini-3.8-flash": {Input: 1000}}
	n, err = tidyAgy(context.Background(), ids, keepAllBut(""), forgetAndLose, totals)
	if err == nil || !strings.Contains(err.Error(), "went down") || n != 100 || batches != 1 {
		t.Fatalf("deleted %d in %d batches, %v; want a stop after the first batch", n, batches, err)
	}

	deleted, batches = nil, 0
	n, err = tidyAgy(context.Background(), ids, func(context.Context, ...string) ([]string, error) {
		return nil, fmt.Errorf("disk full")
	}, forget, totals)
	if err == nil || n != 0 || batches != 0 {
		t.Fatalf("nothing kept, yet deleted %d in %d batches, %v", n, batches, err)
	}
}
