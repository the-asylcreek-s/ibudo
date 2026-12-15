//go:build linux

package remotefs

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"unsafe"
)

const inotifyMask = syscall.IN_CREATE | syscall.IN_DELETE | syscall.IN_MOVED_FROM | syscall.IN_MOVED_TO |
	syscall.IN_DELETE_SELF | syscall.IN_MOVE_SELF | syscall.IN_ATTRIB | syscall.IN_CLOSE_WRITE |
	syscall.IN_ONLYDIR | syscall.IN_DONT_FOLLOW

// defaultWatchBudget is half of what the user may watch at all, up to 8192 directories.
func defaultWatchBudget() int {
	limit := 8192
	if data, err := os.ReadFile("/proc/sys/fs/inotify/max_user_watches"); err == nil {
		if value, err := strconv.Atoi(strings.TrimSpace(string(data))); err == nil {
			limit = min(limit, value/2)
		}
	}
	return limit
}

// inotifier watches one root with an inotify watch per directory.
type inotifier struct {
	file   *os.File
	fd     int
	root   string
	budget *watchBudget
	out    notifySink
	// raw reports every change to a name as it is, for fs.watch; the index's rules drop edits and
	// fold .git and .gitignore into their folder.
	raw bool

	mu     sync.Mutex
	byWD   map[int]string // watch descriptor -> directory, relative to the root
	byRel  map[string]int
	closed bool
}

func platformNotifier(root string, budget *watchBudget, out *batcher) (notifier, error) {
	return newInotifier(root, budget, out, false)
}

func newInotifier(root string, budget *watchBudget, out notifySink, raw bool) (*inotifier, error) {
	fd, err := syscall.InotifyInit1(syscall.IN_CLOEXEC | syscall.IN_NONBLOCK)
	if err != nil {
		if errors.Is(err, syscall.EMFILE) || errors.Is(err, syscall.ENFILE) {
			return nil, errWatchLimit
		}
		return nil, err
	}
	n := &inotifier{
		// A non-blocking descriptor is read through the runtime's poller, so Close unblocks the reader.
		file: os.NewFile(uintptr(fd), "inotify"), fd: fd, root: root, budget: budget, out: out, raw: raw,
		byWD: map[int]string{}, byRel: map[string]int{},
	}
	go n.read()
	return n, nil
}

// watch adds the directory, or renames the watch of one already watched: a moved directory keeps
// its inode, so inotify answers with the descriptor it has, and the path is updated.
func (n *inotifier) watch(rel string) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.closed {
		return errWatchClosed
	}
	wd, err := syscall.InotifyAddWatch(n.fd, filepath.Join(n.root, rel), inotifyMask)
	switch {
	case err == nil:
	case errors.Is(err, syscall.ENOSPC), errors.Is(err, syscall.ENOMEM):
		return errWatchLimit
	case errors.Is(err, syscall.ENOENT), errors.Is(err, syscall.ENOTDIR), errors.Is(err, syscall.EACCES):
		return nil // gone or unreadable: the scan skips it too, and a later event or rebuild finds out
	default:
		return err
	}
	if old, known := n.byWD[wd]; known {
		delete(n.byRel, old)
	} else if !n.budget.take() {
		_, _ = syscall.InotifyRmWatch(n.fd, uint32(wd))
		return errWatchLimit
	}
	n.byWD[wd] = rel
	n.byRel[rel] = wd
	return nil
}

func (n *inotifier) close() {
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.closed {
		return
	}
	n.closed = true
	for range n.byWD {
		n.budget.give()
	}
	clear(n.byWD)
	clear(n.byRel)
	_ = n.file.Close() // closing the descriptor drops every watch
}

func (n *inotifier) read() {
	buffer := make([]byte, 64*1024)
	for {
		count, err := n.file.Read(buffer)
		if err != nil {
			n.mu.Lock()
			closed := n.closed
			n.mu.Unlock()
			if !closed {
				n.out.fail(err)
			}
			return
		}
		for offset := 0; offset+syscall.SizeofInotifyEvent <= count; {
			event := (*syscall.InotifyEvent)(unsafe.Pointer(&buffer[offset]))
			nameEnd := offset + syscall.SizeofInotifyEvent + int(event.Len)
			if nameEnd > count {
				break
			}
			name := string(bytes.TrimRight(buffer[offset+syscall.SizeofInotifyEvent:nameEnd], "\x00"))
			n.handle(int(event.Wd), event.Mask, name)
			offset = nameEnd
		}
	}
}

// handle turns one event into what the index must look at. The rules of D1's event mapping apply:
// a directory that came, went or moved is read again whole, a file is reconciled, and a change to
// .gitignore or .git re-reads its folder because the folder's rules change with it.
func (n *inotifier) handle(wd int, mask uint32, name string) {
	if mask&syscall.IN_Q_OVERFLOW != 0 {
		n.out.fail(errWatchOverflow)
		return
	}
	n.mu.Lock()
	rel, known := n.byWD[wd]
	n.mu.Unlock()
	if !known {
		return
	}
	if mask&(syscall.IN_DELETE_SELF|syscall.IN_MOVE_SELF|syscall.IN_UNMOUNT) != 0 {
		if rel == "" {
			n.out.fail(errWatchRootGone)
			return
		}
		// The parent reports the entry's removal or move. A directory that left the tree
		// keeps a watch nobody wants; one that was only renamed has been added again by now.
		n.forgetUnlessPresent(wd, rel)
		return
	}
	if mask&syscall.IN_IGNORED != 0 {
		n.forget(wd, rel, false)
		return
	}
	entryChanged := mask&(syscall.IN_CREATE|syscall.IN_DELETE|syscall.IN_MOVED_FROM|syscall.IN_MOVED_TO) != 0
	isDir := mask&syscall.IN_ISDIR != 0
	if n.raw {
		switch {
		case name == "":
			if mask&syscall.IN_ATTRIB != 0 {
				n.out.addReread(rel)
			}
		case isDir && entryChanged:
			n.out.addRescan(joinRelative(rel, name))
		case isDir && mask&syscall.IN_ATTRIB != 0:
			n.out.addReread(joinRelative(rel, name))
		case !isDir:
			n.out.addReconcile(joinRelative(rel, name))
		}
		return
	}
	switch {
	case name == "":
		if mask&syscall.IN_ATTRIB != 0 {
			n.out.addReread(rel)
		}
	case name == ".gitignore" || name == ".git":
		n.out.addRescan(rel)
	case isDir && entryChanged:
		n.out.addRescan(joinRelative(rel, name))
	case isDir && mask&syscall.IN_ATTRIB != 0:
		n.out.addReread(joinRelative(rel, name))
	case entryChanged:
		n.out.addReconcile(joinRelative(rel, name))
	}
}

func (n *inotifier) forgetUnlessPresent(wd int, rel string) {
	if _, err := os.Lstat(filepath.Join(n.root, rel)); err == nil {
		return
	}
	n.mu.Lock()
	defer n.mu.Unlock()
	n.forgetLocked(wd, rel, true)
	// Everything below it left too (no event says so), unless a rescan already gave it a new path.
	below := rel + string(filepath.Separator)
	for descendant, path := range n.byWD {
		if strings.HasPrefix(path, below) {
			n.forgetLocked(descendant, path, true)
		}
	}
}

func (n *inotifier) forget(wd int, rel string, remove bool) {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.forgetLocked(wd, rel, remove)
}

func (n *inotifier) forgetLocked(wd int, rel string, remove bool) {
	if n.closed || n.byWD[wd] != rel {
		return
	}
	delete(n.byWD, wd)
	delete(n.byRel, rel)
	n.budget.give()
	if remove {
		_, _ = syscall.InotifyRmWatch(n.fd, uint32(wd))
	}
}

// platformTreeWatch watches every directory of root that fs.watch covers, with one inotify watch each.
// The watch lives until stop: ctx, the request that started it, only cuts the first walk short, because
// that request ends as soon as its reply is sent.
func platformTreeWatch(ctx context.Context, root string, budget *watchBudget, log *changeLog) (func(), error) {
	life, cancel := context.WithCancel(context.Background())
	sink := &treeSink{ctx: life, root: root, log: log}
	n, err := newInotifier(root, budget, sink, true)
	if err != nil {
		cancel()
		return nil, err
	}
	sink.notifier = n
	walkCtx, cancelWalk := context.WithCancel(life)
	endWalk := context.AfterFunc(ctx, cancelWalk)
	err = walkWatch(walkCtx, root, n, log, "", false)
	endWalk()
	cancelWalk()
	if err != nil {
		cancel()
		n.close()
		return nil, err
	}
	return func() {
		cancel()
		n.close()
	}, nil
}
