package daemon

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/usage"
)

// usageDays are the ranges ReqUsage takes; 0 is all of it.
var usageDays = map[int]bool{0: true, 1: true, 7: true, 30: true, 90: true, 180: true, 365: true}

func validateUsage(req protocol.Request) error {
	if !usageDays[req.Days] {
		return fmt.Errorf("daemon: usage covers 1, 7, 30, 90, 180 or 365 days, or 0 for all of it")
	}
	return nil
}

// usageSummary answers ReqUsage: what the agents on this Mac spent over the
// last days, from their own records.
func (d *Daemon) usageSummary(ctx context.Context, req protocol.Request) protocol.Event {
	summary := d.usageScanner().Summary(ctx, req.Days, time.Now())
	return protocol.Event{Type: protocol.EvtUsage, Usage: &summary}
}

// usageScanner is the one reader of the agents' records, made when first
// needed; it keeps what it read, so later asks read only what was added.
func (d *Daemon) usageScanner() *usage.Scanner {
	d.usageOnce.Do(func() {
		if d.usage == nil {
			home, _ := os.UserHomeDir()
			var opts []usage.ScannerOption
			if home != "" {
				opts = append(opts, usage.WithCache(filepath.Join(home, ".agentman", "usage-cache.bin")))
			}
			d.usage = usage.NewScanner(home, usage.NewPrices(home), opts...)
		}
	})
	return d.usage
}

// warmUsage warms the usage scanner soon after the daemon starts so the first
// click on Usage is already cached in memory and persisted on disk.
func (d *Daemon) warmUsage(ctx context.Context) {
	select {
	case <-ctx.Done():
		return
	case <-time.After(3 * time.Second):
	}
	scanner := d.usageScanner()
	scanner.Summary(ctx, 30, time.Now())
	if ctx.Err() != nil {
		return
	}
	scanner.Summary(ctx, 0, time.Now())
}
