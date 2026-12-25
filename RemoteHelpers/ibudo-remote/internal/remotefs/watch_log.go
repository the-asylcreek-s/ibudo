package remotefs

import (
	"math/rand/v2"
	"path"
	"slices"
	"strings"
	"sync"
)

// What fs.watch reports about a root is a log of changes, read by position. A change says where to look, never
// what to do: the client reloads from the disk.

type changeKind uint8

const (
	// changeFile: an entry that is not a directory was created, removed, moved, written or had its attributes changed.
	changeFile changeKind = iota
	// changeDirEntry: a directory was created, removed or moved.
	changeDirEntry
	// changeDirMeta: a directory's own attributes changed (it may have become readable or not).
	changeDirMeta
)

type watchChange struct {
	path string // relative to the watched root; "" is the root itself
	kind changeKind
}

const (
	// What a watcher's log keeps: a reader further behind is told to rescan.
	changeLogMaxEntries = 4096
	changeLogMaxBytes   = 512 * 1024
	// A cursor is the watcher's epoch above this many bits of log position.
	watchCursorPositionBits = 40
	// watchMaxEpoch is the largest epoch a cursor can carry in the bits above the position.
	watchMaxEpoch = 1<<(64-watchCursorPositionBits) - 1
	// One tree answer lists at most this many directories before it asks for a rescan.
	maxTreeDirectories = 64
)

// watchCursor tells one watcher's positions from any other's: a position means something only in the
// log it came from. Epochs start at 1, so no cursor is 0, which asks for a baseline.
func watchCursor(epoch, position uint64) uint64 { return epoch<<watchCursorPositionBits | position }

// randomWatchEpoch is a non-zero epoch to start a Service's counter from.
func randomWatchEpoch() uint64 { return rand.Uint64N(watchMaxEpoch) + 1 }

// nextWatchEpoch counts on, wrapping within the cursor's bits and skipping 0.
func nextWatchEpoch(epoch uint64) uint64 {
	if epoch >= watchMaxEpoch {
		return 1
	}
	return epoch + 1
}

func splitWatchCursor(cursor uint64) (epoch, position uint64) {
	return cursor >> watchCursorPositionBits, cursor & (1<<watchCursorPositionBits - 1)
}

// changeLog is the bounded history of one watcher. It is safe for concurrent use.
type changeLog struct {
	mu         sync.Mutex
	entries    []watchChange
	bytes      int
	evicted    uint64 // entries dropped from the front: entry i is the (evicted+i+1)th ever logged
	err        error
	wake       chan struct{} // closed, and replaced, on every add and on failure
	failed     chan struct{} // closed on the first failure
	maxEntries int
	maxBytes   int
}

func newChangeLog(maxEntries, maxBytes int) *changeLog {
	return &changeLog{wake: make(chan struct{}), failed: make(chan struct{}), maxEntries: maxEntries, maxBytes: maxBytes}
}

func (l *changeLog) add(change watchChange) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.err != nil {
		return
	}
	l.entries = append(l.entries, change)
	l.bytes += len(change.path)
	for len(l.entries) > l.maxEntries || l.bytes > l.maxBytes {
		l.bytes -= len(l.entries[0].path)
		l.entries[0] = watchChange{} // let the path go
		l.entries = l.entries[1:]
		l.evicted++
	}
	l.notifyLocked()
}

// fail records why the log can no longer be trusted. The first reason stands.
func (l *changeLog) fail(err error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.err != nil {
		return
	}
	l.err = err
	close(l.failed)
	l.notifyLocked()
}

func (l *changeLog) failure() error {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.err
}

func (l *changeLog) notifyLocked() {
	close(l.wake)
	l.wake = make(chan struct{})
}

// position is how many changes have been logged: where a reader that has seen them all stands.
func (l *changeLog) position() uint64 {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.evicted + uint64(len(l.entries))
}

// read returns what was logged after the position and the position to continue from. rescan says the log
// cannot answer: it failed, the reader is behind what it kept, or the position is one it never reached. wake
// closes when the log next changes; it is taken in the same critical section as the read, so a change after
// the read is never missed.
func (l *changeLog) read(position uint64) (changes []watchChange, head uint64, rescan bool, wake <-chan struct{}) {
	l.mu.Lock()
	defer l.mu.Unlock()
	head = l.evicted + uint64(len(l.entries))
	if l.err != nil || position < l.evicted || position > head {
		return nil, head, true, l.wake
	}
	return append([]watchChange(nil), l.entries[position-l.evicted:]...), head, false, l.wake
}

// treeDirectories names the directories whose listing the changes can have altered, and those whose
// contents (and so a search of them) are stale, relative to the root, "." being the root. It asks for a
// rescan, with none, when there are too many to name.
func treeDirectories(changes []watchChange) (directories, invalidated []string, rescan bool) {
	stale := map[string]bool{}
	add := func(directory string, isStale bool) bool {
		known, seen := stale[directory]
		if !seen {
			if len(directories) == maxTreeDirectories {
				return false
			}
			directories = append(directories, directory)
		}
		stale[directory] = known || isStale
		return true
	}
	for _, change := range changes {
		switch change.kind {
		case changeDirMeta:
			if !add(directoryName(change.path), false) {
				return nil, nil, true
			}
		case changeDirEntry:
			if !add(parentDirectory(change.path), false) || (change.path != "" && !add(change.path, true)) {
				return nil, nil, true
			}
		default:
			if !add(parentDirectory(change.path), false) {
				return nil, nil, true
			}
		}
	}
	for _, directory := range directories {
		if stale[directory] {
			invalidated = append(invalidated, directory)
		}
	}
	return directories, invalidated, false
}

func directoryName(rel string) string {
	if rel == "" {
		return "."
	}
	return rel
}

func parentDirectory(rel string) string {
	if parent := path.Dir(rel); parent != "." {
		return parent
	}
	return "."
}

// skippedWatchPath reports whether a watch leaves out what is at rel below root: the noise names the
// client sent, though never .git or what is in it (a branch may be called build/x), and git's object
// store and LFS cache, where one fetch would log thousands of changes nothing reads. A root that is
// itself a git directory is read as one.
func skippedWatchPath(root, rel string, noise []string) bool {
	full := strings.Split(path.Join(root, rel), "/")
	if !slices.Contains(strings.Split(root, "/"), ".git") {
		for _, name := range strings.Split(rel, "/") {
			if name == ".git" {
				break
			}
			if slices.Contains(noise, name) {
				return true
			}
		}
	}
	for i := 0; i+1 < len(full); i++ {
		if full[i] == ".git" && (full[i+1] == "objects" || full[i+1] == "lfs") {
			return true
		}
	}
	return false
}
