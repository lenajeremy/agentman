package protocol

// Usage: what the agents on this Mac spent over a stretch of time, in
// tokens and in what the API would have charged for them, read from each
// agent's own records. The phone and the Mac draw the same summary.

const (
	// ReqUsage asks for the last Days days (1, 7, 30, 90, 180 or 365), or
	// for everything the records hold with 0, answered with an EvtUsage.
	ReqUsage RequestType = "usage"
	EvtUsage EventType   = "usage"
)

// Tokens are counted by kind: fresh input, input read from the cache, input
// written to it, and output, thinking included.
type Tokens struct {
	Input      int64 `json:"input"`
	CacheRead  int64 `json:"cacheRead"`
	CacheWrite int64 `json:"cacheWrite"`
	Output     int64 `json:"output"`
}

// Total is every token the models processed.
func (t Tokens) Total() int64 { return t.Input + t.CacheRead + t.CacheWrite + t.Output }

// Add sums two counts.
func (t Tokens) Add(o Tokens) Tokens {
	return Tokens{Input: t.Input + o.Input, CacheRead: t.CacheRead + o.CacheRead, CacheWrite: t.CacheWrite + o.CacheWrite, Output: t.Output + o.Output}
}

// UsageCost is a cost in dollars split as Tokens are.
type UsageCost struct {
	Input      float64 `json:"input"`
	CacheRead  float64 `json:"cacheRead"`
	CacheWrite float64 `json:"cacheWrite"`
	Output     float64 `json:"output"`
}

func (c UsageCost) Total() float64 { return c.Input + c.CacheRead + c.CacheWrite + c.Output }

// AgentUsage is one agent's share.
type AgentUsage struct {
	Kind     Kind    `json:"kind"`
	Sessions int     `json:"sessions"`
	Tokens   Tokens  `json:"tokens"`
	Cost     float64 `json:"cost"`
	// Credits are what an agent that bills in credits rather than tokens
	// says its turns cost: Kiro, whose records hold no token counts.
	Credits float64 `json:"credits,omitempty"`
}

// UsageBucket is a day (an hour, over the last day) of the chart: each
// agent's cost and tokens, by kind.
type UsageBucket struct {
	// Start is when it begins, in milliseconds since 1970, local midnight
	// for a day.
	Start   int64            `json:"start"`
	Cost    map[Kind]float64 `json:"cost,omitempty"`
	Tokens  map[Kind]int64   `json:"tokens,omitempty"`
	Credits map[Kind]float64 `json:"credits,omitempty"`
}

// ModelUsage is one model's share, under the agent that used it.
type ModelUsage struct {
	Model  string  `json:"model"`
	Kind   Kind    `json:"kind"`
	Tokens Tokens  `json:"tokens"`
	Cost   float64 `json:"cost"`
	// Priced is false for a model with no known price: its cost is left out.
	Priced bool `json:"priced"`
	// Credits are what its turns cost, for an agent that bills in credits.
	Credits float64 `json:"credits,omitempty"`
	// Fast is the part of it Claude ran in fast mode, at a higher price,
	// and Advisor the part spent advising another model during its turns.
	// Both are in Tokens and Cost too; absent when there was none.
	Fast    *UsagePart `json:"fast,omitempty"`
	Advisor *UsagePart `json:"advisor,omitempty"`
}

// UsagePart is part of a model's share.
type UsagePart struct {
	Tokens Tokens  `json:"tokens"`
	Cost   float64 `json:"cost"`
}

// Usage is the summary.
type Usage struct {
	Days int `json:"days"`
	// Hourly is true when the buckets are hours: over the last day.
	Hourly bool `json:"hourly,omitempty"`
	// Unit is how wide the buckets are: "hour", "day", "week" (Monday to
	// Sunday) or "month". Absent from daemons that predate it, whose
	// buckets are hours when Hourly, else days.
	Unit     string    `json:"unit,omitempty"`
	Sessions int       `json:"sessions"`
	Tokens   Tokens    `json:"tokens"`
	Cost     UsageCost `json:"cost"`
	// Credits are what agents that bill in credits said their turns cost:
	// a measure of its own, not part of Cost.
	Credits float64 `json:"credits,omitempty"`
	// CacheSavings is what reading from the cache saved over fresh input.
	CacheSavings float64       `json:"cacheSavings"`
	Agents       []AgentUsage  `json:"agents"`
	Buckets      []UsageBucket `json:"buckets"`
	Models       []ModelUsage  `json:"models"`
	// Kept is the part of Tokens and Cost from conversations that are gone
	// from the agents' own records since: absent when there is none.
	Kept *UsagePart `json:"kept,omitempty"`
	// Skipped counts records that couldn't be read: usage may be short.
	Skipped int `json:"skipped,omitempty"`
}
