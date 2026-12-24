//go:build darwin && cgo

package remotefs

import (
	"context"
	"strings"
	"sync"

	"ibudo-remote/fsevents"
)

// platformTreeWatch follows root with one FSEvents stream, which covers the whole tree: it costs no
// descriptor per directory, and takes none of the budget.
func platformTreeWatch(_ context.Context, root string, noise []string, _ *watchBudget, log *changeLog) (func(), error) {
	stream, code := fsevents.StartStream(root, fsevents.LogMaxEntries, fsevents.LogMaxBytes)
	if code != "" {
		return nil, errWatchLimit
	}
	w := &fseventsTree{
		stream: stream, root: root, noise: noise, diskRoot: fsevents.DiskPath(root), log: log,
		stop: make(chan struct{}), done: make(chan struct{}),
	}
	go w.follow(stream.FollowPosition())
	return w.close, nil
}

type fseventsTree struct {
	stream   *fsevents.Stream
	root     string
	noise    []string
	diskRoot string
	log      *changeLog
	stop     chan struct{}
	done     chan struct{}
	once     sync.Once
}

func (w *fseventsTree) close() {
	w.once.Do(func() {
		close(w.stop)
		<-w.done
		w.stream.Destroy()
	})
}

func (w *fseventsTree) follow(position uint64) {
	defer close(w.done)
	for {
		events, head, rescan, wake := w.stream.Follow(position)
		if rescan {
			w.log.fail(errWatchOverflow) // the stream lost events, or the root moved
			return
		}
		position = head
		changes, ok := treeChangesFromFSEvents(events, w.diskRoot, w.root, w.noise)
		if !ok {
			w.log.fail(errWatchOverflow)
			return
		}
		for _, change := range changes {
			w.log.add(change)
		}
		select {
		case <-w.stop:
			return
		case <-wake:
		}
	}
}

// treeChangesFromFSEvents reads FSEvents entries as changes below the root, spelled as the stream
// spells them (diskRoot). ok is false when the events cannot be trusted: dropped, merged, or the root moved.
func treeChangesFromFSEvents(events []fsevents.WatchEvent, diskRoot, root string, noise []string) (changes []watchChange, ok bool) {
	prefix := strings.TrimSuffix(diskRoot, "/") + "/"
	for _, event := range events {
		if event.Flags&fsevents.PoisonFlags != 0 {
			return nil, false
		}
		rel := ""
		switch {
		case event.Path == strings.TrimSuffix(diskRoot, "/"):
		case strings.HasPrefix(event.Path, prefix):
			rel = event.Path[len(prefix):]
		default:
			continue
		}
		if insideSkipped(root, rel, noise) {
			continue
		}
		flags := event.Flags
		entryChanged := flags&(fsevents.FlagItemCreated|fsevents.FlagItemRemoved|fsevents.FlagItemRenamed|fsevents.FlagItemCloned) != 0
		switch {
		case flags&fsevents.FlagItemIsDir != 0 && entryChanged:
			changes = append(changes, watchChange{rel, changeDirEntry})
		case flags&fsevents.FlagItemIsDir != 0:
			if flags&(fsevents.FlagItemInodeMeta|fsevents.FlagItemChangeOwner) != 0 {
				changes = append(changes, watchChange{rel, changeDirMeta}) // it may have become readable
			}
		case rel != "" && (entryChanged || flags&(fsevents.FlagItemModified|fsevents.FlagItemInodeMeta|fsevents.FlagItemChangeOwner) != 0):
			changes = append(changes, watchChange{rel, changeFile})
		}
	}
	return changes, true
}
