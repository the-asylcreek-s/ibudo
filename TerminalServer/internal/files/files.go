package files

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

var fileSearchPages = struct {
	sync.Mutex
	next   uint64
	values map[string]fileSearchPageSet
}{values: map[string]fileSearchPageSet{}}

type fileSearchPageSet struct {
	data    []json.RawMessage
	expires time.Time
	owner   hostapi.Identity
	root    string
	bytes   int
}

func ResolveCode(err error) string {
	switch {
	case errors.Is(err, os.ErrNotExist):
		return "not_found"
	case errors.Is(err, os.ErrPermission):
		return "permission_denied"
	case errors.Is(err, syscall.ENOTDIR):
		return "not_directory"
	}
	return "invalid_path"
}

// Files watches feed back into the indexer. An ancestor watch must ignore
// Ibudo's own state, including index writes and the traces produced by refreshes.
func TreeWatchExclusions(root, stateDir string) []string {
	dirs := []string{stateDir}
	appDir := filepath.Dir(stateDir)
	supportDir := filepath.Dir(appDir)
	libraryDir := filepath.Dir(supportDir)
	if filepath.Base(stateDir) == "server" && filepath.Base(supportDir) == "Application Support" && filepath.Base(libraryDir) == "Library" {
		// The state directory stays listed for a watch rooted at the app directory itself.
		dirs = append(dirs, appDir, filepath.Join(libraryDir, "Logs", filepath.Base(appDir)))
	}
	watched, err := os.Stat(root)
	if err != nil {
		return nil
	}
	var excluded []string
	for _, dir := range dirs {
		resolved, err := filepath.EvalSymlinks(dir)
		if err != nil {
			continue
		}
		// Compared by identity: on a case-insensitive volume the root can be spelled differently.
		for parent := filepath.Dir(resolved); ; parent = filepath.Dir(parent) {
			if info, err := os.Stat(parent); err == nil && os.SameFile(info, watched) {
				excluded = append(excluded, resolved)
				break
			}
			if parent == filepath.Dir(parent) {
				break
			}
		}
	}
	return excluded
}

const (
	// PageRecords is how many values one page holds at most. A 50,000-file index is 25 round trips.
	PageRecords = 2048
	// pageByteBudget keeps a page of long paths well under the transport payload limit; such a page
	// is split in halves until it fits.
	pageByteBudget = hostapi.PayloadLimit / 2
)

// Snapshots bound transport pages without rescanning a changing directory. They
// expire on abandonment and are released after the last page.
func StorePages[T any](values []T, root string, owner hostapi.Identity) (string, int, string) {
	if len(values) == 0 {
		return "", 0, ""
	}
	pages := []json.RawMessage{}
	bytes := 0
	var add func(chunk []T) bool
	add = func(chunk []T) bool {
		data, err := json.Marshal(chunk)
		if err != nil {
			return false
		}
		if len(data) > pageByteBudget && len(chunk) > 1 {
			middle := len(chunk) / 2
			return add(chunk[:middle]) && add(chunk[middle:])
		}
		bytes += len(data)
		if len(data) > hostapi.PayloadLimit || bytes > 32*1024*1024 {
			return false
		}
		pages = append(pages, data)
		return true
	}
	for start := 0; start < len(values); start += PageRecords {
		if !add(values[start:min(start+PageRecords, len(values))]) {
			return "", 0, "too_large"
		}
	}
	fileSearchPages.Lock()
	defer fileSearchPages.Unlock()
	for key, value := range fileSearchPages.values {
		if time.Now().After(value.expires) {
			delete(fileSearchPages.values, key)
		}
	}
	totalBytes := bytes
	for _, value := range fileSearchPages.values {
		totalBytes += value.bytes
	}
	if len(fileSearchPages.values) >= 8 || totalBytes > 32*1024*1024 {
		return "", 0, "busy"
	}
	fileSearchPages.next++
	token := fmt.Sprint(fileSearchPages.next)
	fileSearchPages.values[token] = fileSearchPageSet{data: pages, expires: time.Now().Add(time.Minute), owner: owner, root: root, bytes: bytes}
	// A cancelled listing may never make another request to trigger cleanup.
	// Capture only the monotonically assigned token, never the page buffers.
	time.AfterFunc(time.Minute, func() {
		fileSearchPages.Lock()
		delete(fileSearchPages.values, token)
		fileSearchPages.Unlock()
	})
	return token, len(pages), ""
}

// Page returns one stored page of a files.list or files.index.open result. The last page
// releases the set.
func Page(token, root string, page int, owner hostapi.Identity) (json.RawMessage, string) {
	fileSearchPages.Lock()
	defer fileSearchPages.Unlock()
	pages, ok := fileSearchPages.values[token]
	if !ok || pages.owner != owner || pages.root != root || time.Now().After(pages.expires) || page < 0 || page >= len(pages.data) {
		return nil, "stale_cursor"
	}
	value := pages.data[page]
	if page == len(pages.data)-1 {
		delete(fileSearchPages.values, token)
	}
	return value, ""
}
