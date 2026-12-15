package files

import (
	"path/filepath"
	"slices"
	"strings"
)

// WatchEvent is one FSEvents entry: the event id, its flags and the on-disk path.
type WatchEvent struct {
	ID    uint64
	Flags uint32
	Path  string
}

// An event with any of these flags makes the stream's history untrustworthy: the
// watched root moved, or events were dropped or merged.
const poisonFlags = flagMustScanSubDirs | flagUserDropped | flagKernelDropped |
	flagEventIDsWrapped | flagRootChanged | flagMount | flagUnmount

// maxWatchDirectories is how many distinct directories one answer lists before it
// asks for a full rescan instead.
const maxWatchDirectories = 64

// eventLog is the bounded history of one stream. Each reader asks for the events
// after its own cursor. It is not synchronized: the watcher guards it.
type eventLog struct {
	entries              []WatchEvent
	bytes                int
	maxEntries, maxBytes int
	// floor is the highest id evicted: a cursor below it has missed events.
	floor, head uint64
	// evicted counts the entries dropped from the front, so entry i of the slice is the
	// (evicted+i+1)th ever logged. A reader that follows by position needs no help from the ids.
	evicted uint64
	// poisoned is sticky: after it, every reader is told to rescan.
	poisoned bool
}

func newEventLog(maxEntries, maxBytes int, head uint64) *eventLog {
	return &eventLog{maxEntries: maxEntries, maxBytes: maxBytes, head: head}
}

func (l *eventLog) poison() { l.poisoned = true }

func (l *eventLog) add(event WatchEvent) {
	if event.Flags&poisonFlags != 0 {
		l.poisoned = true
	}
	// A root change carries id 0: it poisons but has no place in the history.
	if event.ID == 0 {
		return
	}
	l.head = max(l.head, event.ID)
	l.entries = append(l.entries, event)
	l.bytes += len(event.Path)
	for len(l.entries) > l.maxEntries || l.bytes > l.maxBytes {
		evicted := l.entries[0]
		l.entries[0] = WatchEvent{} // let the path go
		l.entries = l.entries[1:]
		l.bytes -= len(evicted.Path)
		l.evicted++
		l.floor = max(l.floor, evicted.ID)
	}
}

// position is how many events have been logged: a follower's cursor, which says where in the
// arrival order it stands. FSEvents does not deliver its ids in order (events of one directory come
// together, with ids that can be lower than a neighbour's that came before), so an id cursor would
// skip events a later batch brings.
func (l *eventLog) position() uint64 { return l.evicted + uint64(len(l.entries)) }

// since returns the events logged after the position, in arrival order. rescan says the log cannot
// answer: it is poisoned, or the follower is behind the oldest entry kept.
func (l *eventLog) since(position uint64) (events []WatchEvent, rescan bool) {
	if l.poisoned || position < l.evicted {
		return nil, true
	}
	return slices.Clone(l.entries[min(position-l.evicted, uint64(len(l.entries))):]), false
}

// view is what one reader cares about.
type view struct {
	// root is the on-disk spelling of the watched root, which directories are
	// reported relative to.
	root string
	// An empty target matches every event; otherwise an event must be on the
	// target or the alias, or on one of their ancestors.
	target, alias string
	exclusions    []string // events under these are ignored by a collecting view
	collect       bool     // derive the directories to reload
	events        bool     // return the matching events
}

func (v view) keeps(path string) bool {
	if v.collect {
		for _, exclusion := range v.exclusions {
			if path == exclusion || strings.HasPrefix(path, exclusion+"/") {
				return false
			}
		}
	}
	return v.target == "" || implicates(path, v.target) || implicates(path, v.alias)
}

// implicates reports whether an event at path touches target: the path is the
// target or one of its ancestors.
func implicates(path, target string) bool {
	if target == "" {
		return false
	}
	return path == target || (strings.HasPrefix(target, path) && len(target) > len(path) && target[len(path)] == '/')
}

// read reports what happened after the cursor. A reader that missed evicted
// events, or any reader of a poisoned log, gets a rescan.
func (l *eventLog) read(v view, after uint64) WatchResult {
	head := max(l.head, after)
	if l.poisoned || after < l.floor {
		return WatchResult{After: head, Changed: true, Rescan: true}
	}
	result := WatchResult{After: head}
	var kept []WatchEvent
	for _, event := range l.entries {
		if event.ID <= after || !v.keeps(event.Path) {
			continue
		}
		result.Changed = true
		if !v.collect && !v.events {
			break
		}
		kept = append(kept, event)
	}
	if v.events {
		result.Events = kept
	}
	if v.collect {
		directories, invalidated, rescan := changedDirectories(v.root, kept)
		result.Directories, result.InvalidatedDirectories, result.Rescan = directories, invalidated, rescan
	}
	return result
}

// changedDirectories names the directories whose listing the events can have
// changed, relative to root, and those whose contents (a search) are stale. It
// reports rescan, with no directories, when the events cannot be bounded.
func changedDirectories(root string, events []WatchEvent) (paths, invalidated []string, rescan bool) {
	var directories []string
	invalidate := map[string]bool{}
	add := func(directory string, stale bool) bool {
		if _, known := invalidate[directory]; !known {
			if len(directories) == maxWatchDirectories {
				return false
			}
			directories = append(directories, directory)
			invalidate[directory] = false
		}
		invalidate[directory] = invalidate[directory] || stale
		return true
	}
	for _, event := range events {
		flags := event.Flags
		if flags&poisonFlags != 0 {
			return nil, nil, true
		}
		isDir := flags&flagItemIsDir != 0
		entryChanged := flags&(flagItemCreated|flagItemRemoved|flagItemRenamed|flagItemCloned) != 0
		fileModified := flags&flagItemModified != 0 && !isDir
		// A permission or owner change decides whether the directory can be listed, so reload it.
		if !entryChanged && isDir && flags&(flagItemInodeMeta|flagItemChangeOwner) != 0 && !add(event.Path, false) {
			return nil, nil, true
		}
		if !entryChanged && !fileModified {
			continue
		}
		// A hard link's size can also change in a directory absent from this batch.
		if fileModified && flags&flagItemIsHardlink != 0 {
			return nil, nil, true
		}
		separator := strings.LastIndexByte(event.Path, '/')
		if separator < 0 {
			return nil, nil, true
		}
		parent := event.Path[:separator]
		if separator == 0 {
			parent = "/"
		}
		if !add(parent, false) || (entryChanged && isDir && !add(event.Path, true)) {
			return nil, nil, true
		}
	}
	paths = make([]string, 0, len(directories))
	for _, directory := range directories {
		relative, err := filepath.Rel(root, directory)
		if err != nil || relative == ".." || strings.HasPrefix(relative, ".."+string(filepath.Separator)) {
			return nil, nil, true
		}
		paths = append(paths, relative)
		if invalidate[directory] {
			invalidated = append(invalidated, relative)
		}
	}
	return paths, invalidated, false
}
