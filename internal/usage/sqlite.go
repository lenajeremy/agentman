package usage

import (
	"database/sql"
	"net/url"
	"os"
	"path/filepath"

	_ "modernc.org/sqlite"
)

// openReadOnlySQLite opens a SQLite database read-only in process so usage
// scans never spawn external sqlite3 subprocesses. When no -wal file is
// present the database is quiescent and opened immutable so SQLite skips
// lock and -shm probes.
func openReadOnlySQLite(path string) (*sql.DB, error) {
	slashed := filepath.ToSlash(path)
	if len(slashed) == 0 || slashed[0] != '/' {
		slashed = "/" + slashed
	}
	u := &url.URL{
		Scheme: "file",
		Path:   slashed,
	}
	q := url.Values{}
	q.Set("mode", "ro")
	q.Add("_pragma", "busy_timeout(1000)")
	q.Add("_pragma", "query_only(1)")
	if _, err := os.Stat(path + "-wal"); os.IsNotExist(err) {
		q.Set("immutable", "1")
	}
	u.RawQuery = q.Encode()
	db, err := sql.Open("sqlite", u.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)
	return db, nil
}
