package protocol

// File categories used to group changes in Guided Review and the Diff tab.
const (
	ChangeCategoryCode      = "code"
	ChangeCategoryTests     = "tests"
	ChangeCategoryGenerated = "generated"
)

// Chapter roles ordered from the main behavior change to follow-up updates.
const (
	ReviewRoleCore        = "core"
	ReviewRoleConsequence = "consequence"
)

// ReviewGuide is the structured narrative walkthrough of a session's diff:
// a plain headline, the originating user intent, ordered chapters with inline
// file/line anchors and watch-outs, and deterministic file/line breakdowns by
// category.
type ReviewGuide struct {
	Headline         string          `json:"headline"`
	Intent           string          `json:"intent,omitempty"`
	Summary          string          `json:"summary,omitempty"`
	Chapters         []ReviewChapter `json:"chapters"`
	Scope            string          `json:"scope,omitempty"`
	BaseBranch       string          `json:"baseBranch,omitempty"`
	DiffHash         string          `json:"diffHash"`
	GeneratedAt      int64           `json:"generatedAt"`
	// Source is "ai" when written by Agentman's model, or "fallback" when
	// grouped deterministically without a model.
	Source           string `json:"source,omitempty"`
	Note             string `json:"note,omitempty"`
	CodeFiles        int    `json:"codeFiles"`
	TestFiles        int    `json:"testFiles"`
	GeneratedFiles   int    `json:"generatedFiles"`
	CodeAdded        int    `json:"codeAdded"`
	CodeRemoved      int    `json:"codeRemoved"`
	TestAdded        int    `json:"testAdded"`
	TestRemoved      int    `json:"testRemoved"`
	GenAdded         int    `json:"genAdded"`
	GenRemoved       int    `json:"genRemoved"`
	FormattingHidden int    `json:"formattingHidden,omitempty"`
}

// ReviewChapter groups related file edits behind a structured 3-beat narrative:
// what/why (Summary), core mechanism with inline links (Mechanism), and an
// optional subtlety or edge case worth checking (WatchOut).
type ReviewChapter struct {
	ID        string                     `json:"id"`
	Index     int                        `json:"index"`
	Role      string                     `json:"role,omitempty"`
	Title     string                     `json:"title"`
	Summary   string                     `json:"summary"`
	Mechanism string                     `json:"mechanism,omitempty"`
	WatchOut  *ReviewWatchOut            `json:"watchOut,omitempty"`
	Links     []ReviewLink               `json:"links,omitempty"`
	Files     []string                   `json:"files"`
	FileHunks map[string][]ReviewHunkRef `json:"fileHunks,omitempty"`
}

// ReviewWatchOut flags a non-obvious behavior, edge case, or assumption in a
// chapter, anchored to the specific file and line range where it lives.
type ReviewWatchOut struct {
	Text      string `json:"text"`
	Path      string `json:"path"`
	StartLine int    `json:"startLine,omitempty"`
	EndLine   int    `json:"endLine,omitempty"`
	Code      string `json:"code,omitempty"`
}

// ReviewHunkRef scopes a file within a chapter to specific line ranges.
type ReviewHunkRef struct {
	StartLine int    `json:"startLine"`
	EndLine   int    `json:"endLine,omitempty"`
	Label     string `json:"label,omitempty"`
}

// ReviewLink binds a verbatim phrase inside ReviewChapter.Summary or
// ReviewChapter.Mechanism to a file and line range so clicking it jumps
// straight to that hunk.
type ReviewLink struct {
	Text      string `json:"text"`
	Path      string `json:"path"`
	StartLine int    `json:"startLine,omitempty"`
	EndLine   int    `json:"endLine,omitempty"`
	Highlight string `json:"highlight,omitempty"`
}

// ReviewGuideInput bundles the diff snapshot and session context passed from
// the daemon to the manager when writing a Guided Review.
type ReviewGuideInput struct {
	DiffHash         string
	Scope            string
	BaseBranch       string
	Intent           string
	AgentSummary     string
	FormattingHidden int
	Files            []ReviewGuideFile
	Force            bool
}

// ReviewGuideFile is one changed file and its bounded unified diff passed
// from the daemon to the manager when generating a ReviewGuide.
type ReviewGuideFile struct {
	Path     string
	Status   string
	Category string
	Added    int
	Removed  int
	Diff     string
}
