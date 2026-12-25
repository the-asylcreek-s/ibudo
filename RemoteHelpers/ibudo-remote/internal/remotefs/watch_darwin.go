//go:build darwin && cgo

package remotefs

import (
	"sync"

	"ibudo-remote/fsevents"
)

// defaultWatchBudget is unused on macOS: an FSEvents stream costs no descriptor per directory, so
// the only caps are the event log's and the batch's.
func defaultWatchBudget() int { return 0 }

// fseventsNotifier watches one root with a single FSEvents stream. The stream is started before the
// first scan (by newIndexWatch), so events during the scan are logged and replayed to its result;
// the index decides from the disk, so an event the scan already saw does no harm.
type fseventsNotifier struct {
	stream   *fsevents.Stream
	diskRoot string
	out      *batcher
	stop     chan struct{}
	done     chan struct{}
	once     sync.Once
}

func platformNotifier(root string, _ *watchBudget, out *batcher) (notifier, error) {
	stream, code := fsevents.StartStream(root, fsevents.LogMaxEntries, fsevents.LogMaxBytes)
	if code != "" {
		return nil, errWatchLimit
	}
	n := &fseventsNotifier{
		stream: stream, diskRoot: fsevents.DiskPath(root), out: out,
		stop: make(chan struct{}), done: make(chan struct{}),
	}
	go n.follow(stream.FollowPosition())
	return n, nil
}

// watch does nothing: the stream covers the whole tree.
func (n *fseventsNotifier) watch(string) error { return nil }

func (n *fseventsNotifier) close() {
	n.once.Do(func() {
		close(n.stop)
		<-n.done
		n.stream.Destroy()
	})
}

func (n *fseventsNotifier) follow(position uint64) {
	defer close(n.done)
	for {
		events, head, rescan, wake := n.stream.Follow(position)
		if rescan {
			n.out.fail(errWatchOverflow) // the log lost events, or the root moved
			return
		}
		position = head
		if len(events) > 0 {
			changes, rebuild := MapFSEvents(events, n.diskRoot, nil, n.out.noise)
			if rebuild {
				n.out.requestRebuild()
			}
			n.out.addChanges(changes)
		}
		select {
		case <-n.stop:
			return
		case <-wake:
		}
	}
}
