package protocol

// File categories used to group changes in Guided Review and the Diff tab.
const (
	ChangeCategoryCode      = "code"
	ChangeCategoryTests     = "tests"
	ChangeCategoryGenerated = "generated"
)

// ReviewGuide is the structured narrative walkthrough of a session's diff:
// a plain headline, ordered chapters with inline file/line anchors, and
// deterministic file/line breakdowns by category.
type ReviewGuide struct {
	Headline       string          `json:"headline"`
	Summary        string          `json:"summary,omitempty"`
	Chapters       []ReviewChapter `json:"chapters"`
	Scope          string          `json:"scope,omitempty"`
	BaseBranch     string          `json:"baseBranch,omitempty"`
	DiffHash       string          `json:"diffHash"`
	GeneratedAt    int64           `json:"generatedAt"`
	// Source is "ai" when written by Agentman's model, or "fallback" when
	// grouped deterministically without a model.
	Source         string `json:"source,omitempty"`
	Note           string `json:"note,omitempty"`
	CodeFiles      int    `json:"codeFiles"`
	TestFiles      int    `json:"testFiles"`
	GeneratedFiles int    `json:"generatedFiles"`
	CodeAdded      int    `json:"codeAdded"`
	CodeRemoved    int    `json:"codeRemoved"`
	TestAdded      int    `json:"testAdded"`
	TestRemoved    int    `json:"testRemoved"`
	GenAdded       int    `json:"genAdded"`
	GenRemoved     int    `json:"genRemoved"`
}

// ReviewChapter groups related file edits behind one narrative explanation.
type ReviewChapter struct {
	ID      string       `json:"id"`
	Index   int          `json:"index"`
	Title   string       `json:"title"`
	Summary string       `json:"summary"`
	Links   []ReviewLink `json:"links,omitempty"`
	Files   []string     `json:"files"`
}

// ReviewLink binds a verbatim phrase inside ReviewChapter.Summary to a file
// and line range so clicking it jumps straight to that hunk.
type ReviewLink struct {
	Text      string `json:"text"`
	Path      string `json:"path"`
	StartLine int    `json:"startLine,omitempty"`
	EndLine   int    `json:"endLine,omitempty"`
	Highlight string `json:"highlight,omitempty"`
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
