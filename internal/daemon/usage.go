package daemon

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/lenajeremy/agentman/internal/manager"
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
			if d.keptUsagePath != "" {
				opts = append(opts, usage.WithKept(d.keptUsagePath))
			}
			if d.usageHistoryPath != "" {
				opts = append(opts, usage.WithHistory(d.usageHistoryPath))
			}
			d.usage = usage.NewScanner(home, usage.NewPrices(home), opts...)
		}
	})
	return d.usage
}

// warmUsage warms the usage scanner soon after the daemon starts so the first
// click on Usage is already cached in memory and persisted on disk, then takes
// what was spent into the history every hour.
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
	trouble := ""
	keep := func() {
		// Said once, not every hour.
		was := trouble
		trouble = ""
		if err := scanner.Keep(ctx, time.Now()); err != nil {
			if trouble = err.Error(); trouble != was {
				logf("%v", err)
			}
		}
	}
	keep()
	if d.tidyAgy {
		d.tidyAgyRuns(ctx, scanner)
	}
	// Agents delete their old conversations by the day: read within the hour,
	// all of what one cost is in the history before it goes. A read takes only
	// what was added since the last.
	hourly := time.NewTicker(usageKeepEvery)
	defer hourly.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-hourly.C:
			keep()
		}
	}
}

const usageKeepEvery = time.Hour

// SetUsageHistoryFile names the file of what was spent, by agent and hour,
// that Usage goes by once an agent's own records of it are gone.
func (d *Daemon) SetUsageHistoryFile(path string) { d.usageHistoryPath = path }

// SetKeptUsageFile names the file that keeps what deleted Antigravity
// conversations cost. With it, each conversation Agentman's own agy runs
// leave is deleted once what it cost is kept there; tidy also deletes those
// left before.
func (d *Daemon) SetKeptUsageFile(path string, tidy bool) {
	d.keptUsagePath = path
	d.tidyAgy = tidy
	manager.SetAgyUsageKeeper(func(ctx context.Context, ids ...string) ([]string, error) {
		return d.usageScanner().KeepAntigravity(ctx, ids...)
	})
}

// agyTidyQuiet is how long a conversation is left alone after it last
// changed, in case its run hasn't finished.
const agyTidyQuiet = 10 * time.Minute

// agyTidyBatch is how many conversations are kept and deleted at a time.
const agyTidyBatch = 100

// tidyAgyRuns deletes the conversations Agentman's own agy runs left before
// they were deleted as they finished, keeping what each cost for Usage. After
// each batch, Usage's Antigravity totals are read again: should any have gone
// down, something wasn't kept, and nothing more is deleted.
func (d *Daemon) tidyAgyRuns(ctx context.Context, scanner *usage.Scanner) {
	runs, err := scanner.AgentmanAntigravityRuns(ctx)
	if err != nil {
		return
	}
	var ids []string
	for _, run := range runs {
		if time.Since(run.Modified) > agyTidyQuiet {
			ids = append(ids, run.ID)
		}
	}
	if len(ids) == 0 {
		return
	}
	logf("antigravity: deleting %d conversations Agentman's runs left, their usage kept", len(ids))
	n, err := tidyAgy(ctx, ids, scanner.KeepAntigravity, manager.ForgetAgyConversations, scanner.AntigravityTotals)
	if err != nil {
		logf("antigravity: deleted %d of %d, then stopped: %v", n, len(ids), err)
		return
	}
	logf("antigravity: deleted %d conversations Agentman's runs left", n)
}

// tidyAgy keeps and deletes conversations a batch at a time, and stops
// should the totals go down.
func tidyAgy(
	ctx context.Context,
	ids []string,
	keep func(context.Context, ...string) ([]string, error),
	forget func(context.Context, []string) error,
	totals func(context.Context) map[string]protocol.Tokens,
) (int, error) {
	deleted := 0
	before := totals(ctx)
	for start := 0; start < len(ids); start += agyTidyBatch {
		kept, err := keep(ctx, ids[start:min(start+agyTidyBatch, len(ids))]...)
		if err != nil {
			return deleted, err
		}
		if len(kept) == 0 {
			continue
		}
		run, cancel := context.WithTimeout(ctx, time.Minute+time.Duration(len(kept))*time.Second)
		err = forget(run, kept)
		cancel()
		if err != nil {
			return deleted, err
		}
		deleted += len(kept)
		after := totals(ctx)
		for model, was := range before {
			now := after[model]
			if now.Input < was.Input || now.CacheRead < was.CacheRead || now.CacheWrite < was.CacheWrite || now.Output < was.Output {
				return deleted, fmt.Errorf("the usage of %s went down from %d tokens to %d", model, was.Total(), now.Total())
			}
		}
		before = after
	}
	return deleted, nil
}

func logf(format string, args ...any) {
	if Logf != nil {
		Logf(format, args...)
	}
}
