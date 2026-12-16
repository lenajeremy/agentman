package source

import (
	"path/filepath"
	"strings"
)

// HelperFolderPrefix starts the name of the temporary folder Agentman runs
// an agent's CLI in for its own short jobs: a title, a brief (see
// manager/subscription.go). One folder a job, thousands a week.
const HelperFolderPrefix = "agentman-sub-"

// IsHelperFolder reports whether dir is one Agentman ran a job of its own
// in. What ran there is no session or project of the user's, and is left out
// of every list, count and search.
func IsHelperFolder(dir string) bool {
	return strings.HasPrefix(filepath.Base(dir), HelperFolderPrefix)
}
