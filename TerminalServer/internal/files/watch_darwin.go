package files

/*
#cgo LDFLAGS: -framework CoreServices -framework CoreFoundation
#include <CoreServices/CoreServices.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/param.h>
#include <unistd.h>

static char *files_disk_name(const char *path) {
 struct attrlist attrs = {.bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_NAME};
 struct { uint32_t length; attrreference_t name; char buffer[MAXPATHLEN]; } result;
 if (getattrlist(path, &attrs, &result, sizeof(result), FSOPT_NOFOLLOW) != 0) return NULL;
 return strdup((char *)&result.name + result.name.attr_dataoffset);
}

typedef struct {
 FSEventStreamRef stream;
 dispatch_queue_t queue;
 _Atomic uint64_t revision;
 _Atomic int changed;
 // Set by a flag that makes the stream's own history untrustworthy: the watched
 // root moved, or events were dropped or merged. A pooled stream is retired
 // after it has reported this once.
 _Atomic int poisoned;
 // The callback writes a byte to wake_fds[1] for every matching batch. Go reads
 // wake_fds[0]; both ends are non-blocking.
 int wake_fds[2];
 char *target;
 char *alias;
 int collect_directories;
 int rescan;
 size_t directory_count;
 char *directories[64];
 unsigned char invalidated[64];
} FilesWatch;
static int files_implicates(const char *path, const char *target) {
 if (!target) return 0;
 size_t length=strlen(path);
 return strcmp(path,target)==0 || (strncmp(path,target,length)==0 && target[length]=='/');
}
static void files_add_directory(FilesWatch *watch, const char *path, size_t length, int invalidate) {
 if (watch->rescan) return;
 for (size_t i = 0; i < watch->directory_count; i++) {
  if (strlen(watch->directories[i]) == length && strncmp(watch->directories[i], path, length) == 0) {
   if (invalidate) watch->invalidated[i] = 1;
   return;
  }
 }
 if (watch->directory_count == sizeof(watch->directories) / sizeof(watch->directories[0])) {
  watch->rescan = 1;
  return;
 }
 char *directory = strndup(path, length);
 if (!directory) {
  watch->rescan = 1;
  return;
 }
 size_t index = watch->directory_count++;
 watch->directories[index] = directory;
 watch->invalidated[index] = invalidate;
}

static void files_record_directory(FilesWatch *watch, const char *path, FSEventStreamEventFlags flags) {
 if (watch->rescan) return;
 if (flags & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
              kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped |
              kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount |
              kFSEventStreamEventFlagUnmount)) {
  watch->rescan = 1;
  return;
 }
 int entry_changed = flags & (kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved |
                              kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemCloned);
 int file_modified = (flags & kFSEventStreamEventFlagItemModified) && !(flags & kFSEventStreamEventFlagItemIsDir);
 // A permission or owner change decides whether the directory can be listed, so reload it.
 if (!entry_changed && (flags & kFSEventStreamEventFlagItemIsDir) &&
     (flags & (kFSEventStreamEventFlagItemInodeMetaMod | kFSEventStreamEventFlagItemChangeOwner))) {
  files_add_directory(watch, path, strlen(path), 0);
 }
 if (!entry_changed && !file_modified) return;
 // A hard link's size can also change in a directory absent from this batch.
 if (file_modified && (flags & kFSEventStreamEventFlagItemIsHardlink)) {
  watch->rescan = 1;
  return;
 }
 const char *separator = strrchr(path, '/');
 if (!separator) {
  watch->rescan = 1;
  return;
 }
 size_t length = separator == path ? 1 : (size_t)(separator - path);
 files_add_directory(watch, path, length, 0);
 if (entry_changed && (flags & kFSEventStreamEventFlagItemIsDir)) {
  files_add_directory(watch, path, strlen(path), 1);
 }
}
static void files_callback(ConstFSEventStreamRef stream, void *info, size_t count, void *paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
 FilesWatch *watch=info;
 int matched=0;
 for (size_t i=0;i<count;i++) {
  if (!(flags[i]&kFSEventStreamEventFlagHistoryDone)) {
   if (ids[i] != 0) atomic_store(&watch->revision,ids[i]);
   if (flags[i] & (kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped |
                   kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped |
                   kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount |
                   kFSEventStreamEventFlagUnmount)) {
    atomic_store(&watch->poisoned,1);
   }
   const char *path=((const char **)paths)[i];
   if (!watch->target || files_implicates(path,watch->target) || files_implicates(path,watch->alias)) {
    if (watch->collect_directories) files_record_directory(watch,path,flags[i]);
    atomic_store(&watch->changed,1);
    matched=1;
   }
  }
 }
 if (matched) {
  // A full pipe already holds a pending wake, so a failed write loses nothing.
  char byte=1;
  ssize_t written=write(watch->wake_fds[1],&byte,1);
  (void)written;
 }
}
static int files_make_pipe(int fds[2]) {
 if (pipe(fds) != 0) return -1;
 for (int i=0;i<2;i++) {
  if (fcntl(fds[i],F_SETFL,O_NONBLOCK) != 0 || fcntl(fds[i],F_SETFD,FD_CLOEXEC) != 0) {
   close(fds[0]);close(fds[1]);
   return -1;
  }
 }
 return 0;
}
// A failed start releases whatever it had made, including both pipe ends.
static void files_abort(FilesWatch *watch, int scheduled_stream, int queue) {
 if (scheduled_stream) {FSEventStreamInvalidate(watch->stream);FSEventStreamRelease(watch->stream);}
 if (queue) dispatch_release(watch->queue);
 close(watch->wake_fds[0]);close(watch->wake_fds[1]);
 free(watch->target);free(watch->alias);free(watch);
}
static FilesWatch *files_start(const char *path, const char *target, const char *alias, uint64_t since, const char **excluded, int excluded_count, int collect_directories) {
 FilesWatch *watch=calloc(1,sizeof(FilesWatch));
 if (files_make_pipe(watch->wake_fds) != 0) {free(watch);return NULL;}
 watch->collect_directories=collect_directories;
 if (target && target[0]) watch->target=strdup(target);
 if (alias && alias[0]) watch->alias=strdup(alias);
 uint64_t initial=since ? since : FSEventsGetCurrentEventId();
 atomic_store(&watch->revision,initial);
 CFStringRef string=CFStringCreateWithCString(NULL,path,kCFStringEncodingUTF8);
 if (!string) {files_abort(watch,0,0);return NULL;}
 CFArrayRef paths=CFArrayCreate(NULL,(const void **)&string,1,&kCFTypeArrayCallBacks);
 FSEventStreamContext context={0,watch,NULL,NULL,NULL};
 watch->stream=FSEventStreamCreate(NULL,files_callback,&context,paths,initial,0.15,kFSEventStreamCreateFlagFileEvents|kFSEventStreamCreateFlagWatchRoot|kFSEventStreamCreateFlagNoDefer);
 CFRelease(paths);CFRelease(string);
 if (!watch->stream) {files_abort(watch,0,0);return NULL;}
 if (excluded_count) {
  CFMutableArrayRef exclusions=CFArrayCreateMutable(NULL,excluded_count,&kCFTypeArrayCallBacks);
  for (int i=0;i<excluded_count;i++) {
   CFStringRef exclusion=CFStringCreateWithCString(NULL,excluded[i],kCFStringEncodingUTF8);
   if (exclusion) {CFArrayAppendValue(exclusions,exclusion);CFRelease(exclusion);}
  }
  Boolean applied=FSEventStreamSetExclusionPaths(watch->stream,exclusions);
  CFRelease(exclusions);
  if (!applied) {files_abort(watch,1,0);return NULL;}
 }
 watch->queue=dispatch_queue_create("ibudo.server.files",NULL);
 FSEventStreamSetDispatchQueue(watch->stream,watch->queue);
 if (!FSEventStreamStart(watch->stream)) {files_abort(watch,1,1);return NULL;}
 return watch;
}
static uint64_t files_current_event_id(void) {return FSEventsGetCurrentEventId();}
static int files_changed(FilesWatch *watch) {return atomic_load(&watch->changed);}
static uint64_t files_revision(FilesWatch *watch) {return atomic_load(&watch->revision);}
static int files_poisoned(FilesWatch *watch) {return atomic_load(&watch->poisoned);}
static int files_wake_read_fd(FilesWatch *watch) {return watch->wake_fds[0];}
static void files_barrier(void *unused) {}
typedef struct { uint64_t revision; int changed; } FilesWatchResult;
static FilesWatchResult files_stop(FilesWatch *watch) {
 FSEventStreamStop(watch->stream);FSEventStreamInvalidate(watch->stream);
 dispatch_sync_f(watch->queue,NULL,files_barrier);
 FilesWatchResult result={atomic_load(&watch->revision),atomic_load(&watch->changed)};
 FSEventStreamRelease(watch->stream);dispatch_release(watch->queue);
 watch->stream=NULL;
 return result;
}
// The read end belongs to Go, which closes it before calling this.
static void files_free(FilesWatch *watch) {
 if (watch->stream) files_stop(watch);
 close(watch->wake_fds[1]);
 for (size_t i = 0; i < watch->directory_count; i++) free(watch->directories[i]);
 free(watch->target);free(watch->alias);free(watch);
}
*/
import "C"
import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"
)

// WatchResult is what one wait reports. After is the OS event cursor to pass to
// the next wait. Directories is nil unless the watch collects them: nil asks for
// a full rescan, an empty list carries only a search invalidation.
type WatchResult struct {
	After                  uint64   `json:"after"`
	Changed                bool     `json:"changed"`
	Directories            []string `json:"directories"`
	InvalidatedDirectories []string `json:"invalidatedDirectories,omitempty"`
}

const (
	watchWaitBudget = 24 * time.Second
	// A git watch asks again as soon as it is answered, so a stream outlives its
	// answer by this long instead of being rebuilt for the next poll.
	watchPoolIdleTTL = 45 * time.Second
)

func Wait(ctx context.Context, path string, after uint64) (WatchResult, string) {
	return defaultWatchPool.wait(ctx, path, "", "", after, nil, false)
}

func WaitTarget(ctx context.Context, path, target, alias string, after uint64, exclusions []string, collectDirectories bool) (any, string) {
	result, code := defaultWatchPool.wait(ctx, path, target, alias, after, exclusions, collectDirectories)
	if code != "" {
		return nil, code
	}
	return result, ""
}

// CloseWatchPool stops every pooled stream. Streams a wait still holds stop when
// it returns.
func CloseWatchPool() { defaultWatchPool.close() }

// watcher is one FSEventStream and the goroutine that turns its pipe wakes into
// broadcasts. A waiter takes the channel before it checks the stream, so a wake
// after the check is never lost.
type watcher struct {
	watch  *C.FilesWatch
	reader *os.File
	// start is the cursor the stream began at: it holds every event after it.
	start uint64
	// byRev streams have no target filter and collect no directories, so any
	// event after a cursor is a change and the stream can answer waiters with
	// different cursors. Others report the callback's own flag.
	byRev bool

	mu      sync.Mutex
	wake    chan struct{}
	wakeups atomic.Int64

	// Guarded by the pool's mutex.
	path    string
	refs    int
	pooled  bool
	idle    *time.Timer
	idleGen uint64
}

func startWatcher(path, target, alias string, after uint64, exclusions []string, collect bool) (*watcher, string) {
	cpath := C.CString(path)
	defer C.free(unsafe.Pointer(cpath))
	ctarget := C.CString(filesWatchDiskPath(target))
	defer C.free(unsafe.Pointer(ctarget))
	calias := C.CString(filesWatchDiskPath(alias))
	defer C.free(unsafe.Pointer(calias))
	var cexclusions []*C.char
	for _, path := range exclusions {
		exclusion := C.CString(path)
		defer C.free(unsafe.Pointer(exclusion))
		cexclusions = append(cexclusions, exclusion)
	}
	var collectFlag C.int
	if collect {
		collectFlag = 1
	}
	watch := C.files_start(cpath, ctarget, calias, C.uint64_t(after), unsafe.SliceData(cexclusions), C.int(len(cexclusions)), collectFlag)
	if watch == nil {
		return nil, "watch_failed"
	}
	w := &watcher{
		watch:  watch,
		reader: os.NewFile(uintptr(C.files_wake_read_fd(watch)), "files-watch-wake"),
		start:  after,
		byRev:  target == "" && alias == "" && !collect,
		wake:   make(chan struct{}),
		path:   path,
	}
	if after == 0 {
		w.start = uint64(C.files_revision(watch))
	}
	go w.pump()
	return w, ""
}

// pump blocks in the runtime's poller, not on a timer, until the callback writes.
func (w *watcher) pump() {
	buffer := make([]byte, 64)
	for {
		if _, err := w.reader.Read(buffer); err != nil {
			return
		}
		w.wakeups.Add(1)
		w.mu.Lock()
		close(w.wake)
		w.wake = make(chan struct{})
		w.mu.Unlock()
	}
}

func (w *watcher) wakeChannel() <-chan struct{} {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.wake
}

// observe reports whether anything changed after the cursor.
func (w *watcher) observe(after uint64) bool {
	if !w.byRev {
		return C.files_changed(w.watch) != 0
	}
	return uint64(C.files_revision(w.watch)) > after || C.files_poisoned(w.watch) != 0
}

// result is the answer to a wait for events after the cursor. A first wait
// (cursor 0) only asks for the baseline. A stream with directories or a target
// is stopped first, so the callback can no longer change the list being read.
func (w *watcher) result(root string, after uint64) WatchResult {
	if !w.byRev {
		snapshot := C.files_stop(w.watch)
		directories, invalidated := filesWatchDirectories(w.watch, root)
		return WatchResult{uint64(snapshot.revision), snapshot.changed != 0, directories, invalidated}
	}
	if after == 0 {
		// The stream may be older than this baseline.
		return WatchResult{After: uint64(C.files_current_event_id())}
	}
	return WatchResult{After: max(uint64(C.files_revision(w.watch)), after), Changed: w.observe(after)}
}

func (w *watcher) destroy() {
	if w.watch.stream != nil {
		C.files_stop(w.watch)
	}
	w.reader.Close() // ends pump
	C.files_free(w.watch)
	w.watch = nil
}

// watchPool shares one stream per root among git watch polls and keeps it
// through the gap between two polls.
type watchPool struct {
	idleTTL time.Duration

	mu      sync.Mutex
	entries map[string]*watcher
	closed  bool
	started atomic.Int64 // streams started, for tests
	stopped atomic.Int64
}

var defaultWatchPool = newWatchPool(watchPoolIdleTTL)

func newWatchPool(idleTTL time.Duration) *watchPool {
	return &watchPool{idleTTL: idleTTL, entries: make(map[string]*watcher)}
}

func (p *watchPool) wait(ctx context.Context, path, target, alias string, after uint64, exclusions []string, collect bool) (WatchResult, string) {
	w, code := p.acquire(path, target, alias, after, exclusions, collect)
	if code != "" {
		return WatchResult{}, code
	}
	defer p.release(w)
	deadline := time.NewTimer(watchWaitBudget)
	defer deadline.Stop()
	for {
		wake := w.wakeChannel()
		// First wait returns the baseline immediately. Subsequent waits replay from
		// the OS event cursor so changes between service connections are not lost.
		if after == 0 || w.observe(after) {
			return w.result(path, after), ""
		}
		select {
		case <-ctx.Done():
			return WatchResult{}, "cancelled"
		case <-deadline.C:
			return w.result(path, after), ""
		case <-wake:
		}
	}
}

// acquire returns a stream with a reference held. A root-only watch whose cursor
// the pooled stream covers shares it; every other watch gets a stream of its own,
// stopped by release.
func (p *watchPool) acquire(path, target, alias string, after uint64, exclusions []string, collect bool) (*watcher, string) {
	poolable := target == "" && alias == "" && len(exclusions) == 0 && !collect
	p.mu.Lock()
	defer p.mu.Unlock()
	if poolable && !p.closed {
		if w := p.entries[path]; w != nil && C.files_poisoned(w.watch) != 0 {
			delete(p.entries, path)
			w.pooled = false
			if w.refs == 0 {
				p.destroyLocked(w)
			}
		}
		if w := p.entries[path]; w != nil {
			if after == 0 || after >= w.start {
				w.refs++
				if w.idle != nil {
					w.idle.Stop()
				}
				return w, ""
			}
		} else {
			w, code := startWatcher(path, target, alias, after, exclusions, collect)
			if code != "" {
				return nil, code
			}
			p.started.Add(1)
			w.pooled, w.refs = true, 1
			p.entries[path] = w
			return w, ""
		}
	}
	// Starting under the lock only delays other starts: FSEvents setup is brief.
	w, code := startWatcher(path, target, alias, after, exclusions, collect)
	if code != "" {
		return nil, code
	}
	p.started.Add(1)
	w.refs = 1
	return w, ""
}

func (p *watchPool) release(w *watcher) {
	p.mu.Lock()
	defer p.mu.Unlock()
	w.refs--
	if w.refs > 0 {
		return
	}
	if !w.pooled {
		p.destroyLocked(w)
		return
	}
	if p.closed || C.files_poisoned(w.watch) != 0 {
		// The stream has reported what it knows; the next poll starts afresh.
		p.evictLocked(w)
		return
	}
	w.idleGen++
	generation := w.idleGen
	w.idle = time.AfterFunc(p.idleTTL, func() { p.expire(w, generation) })
}

func (p *watchPool) expire(w *watcher, generation uint64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if w.pooled && w.refs == 0 && w.idleGen == generation {
		p.evictLocked(w)
	}
}

func (p *watchPool) evictLocked(w *watcher) {
	if p.entries[w.path] == w {
		delete(p.entries, w.path)
	}
	w.pooled = false
	p.destroyLocked(w)
}

func (p *watchPool) destroyLocked(w *watcher) {
	w.destroy()
	p.stopped.Add(1)
}

// close stops idle streams now and the rest as their waits return.
func (p *watchPool) close() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.closed = true
	for _, w := range p.entries {
		if w.refs == 0 {
			p.evictLocked(w)
		}
	}
}

// Nil requests a full rescan. An empty list carries a search invalidation
// without any listing changes.
func filesWatchDirectories(watch *C.FilesWatch, root string) (paths, invalidated []string) {
	if watch.collect_directories == 0 || watch.rescan != 0 {
		return nil, nil
	}
	paths = make([]string, 0, int(watch.directory_count))
	if watch.directory_count == 0 {
		return paths, nil
	}
	root = filesWatchDiskPath(root)
	for index, directory := range watch.directories[:int(watch.directory_count)] {
		relative, err := filepath.Rel(root, C.GoString(directory))
		if err != nil || relative == ".." || strings.HasPrefix(relative, ".."+string(filepath.Separator)) {
			return nil, nil
		}
		paths = append(paths, relative)
		if watch.invalidated[index] != 0 {
			invalidated = append(invalidated, relative)
		}
	}
	return paths, invalidated
}

// FSEvents reports on-disk names. Keep symlink components in the alias so
// replacing the link wakes the watch, and keep the spelling of missing names.
func filesWatchDiskPath(path string) string {
	if path == "" || path == "/" {
		return path
	}
	cpath := C.CString(path)
	defer C.free(unsafe.Pointer(cpath))
	name := filepath.Base(path)
	if diskName := C.files_disk_name(cpath); diskName != nil {
		name = C.GoString(diskName)
		C.free(unsafe.Pointer(diskName))
	}
	return filepath.Join(filesWatchDiskPath(filepath.Dir(path)), name)
}
