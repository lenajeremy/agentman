package protocol

// Pull request autocomplete for `#` mentions in the composer.
const (
	// ReqListPRs lists recent pull requests in a session's repository (or a
	// launch folder in Path when SessionID is empty), filtered by Text.
	// Answered with EvtPRs.
	ReqListPRs RequestType = "list_prs"
	EvtPRs     EventType   = "prs"
)

// PullRequest is one GitHub pull request returned by ReqListPRs for `#`
// mentions in the composer.
type PullRequest struct {
	Number    int    `json:"number"`
	Title     string `json:"title"`
	State     string `json:"state"`
	Branch    string `json:"branch,omitempty"`
	Author    string `json:"author,omitempty"`
	URL       string `json:"url,omitempty"`
	Draft     bool   `json:"draft,omitempty"`
	UpdatedAt string `json:"updatedAt,omitempty"`
}
