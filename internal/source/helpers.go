package source

import (
	"path/filepath"
	"strings"
)

// HelperFolderPrefix starts the name of the temporary folder Agentman runs
// an agent's CLI in for its own short jobs: a title, a brief (see
// manager/subscription.go). One folder a job, thousands a week.
const HelperFolderPrefix = "agentman-sub-"

// helperFolders start the names of every temporary folder Agentman runs an
// agent's CLI in: those jobs, reading Antigravity's plan and its limits
// (limits/antigravity.go), and asking Claude Code its models.
var helperFolders = []string{HelperFolderPrefix, "agentman-agy-", "agentman-claude-models-"}

// IsHelperFolder reports whether dir is one Agentman ran a job of its own
// in. What ran there is no session or project of the user's, and is left out
// of every list, count and search.
func IsHelperFolder(dir string) bool {
	name := filepath.Base(dir)
	for _, prefix := range helperFolders {
		if strings.HasPrefix(name, prefix) {
			return true
		}
	}
	return false
}
