//go:build darwin && cgo

// Package fsevents is one FSEventStream with the bounded log of its events, read by position. The
// terminal server pools streams over it for its file watches; the SSH helper follows one per indexed
// folder.
package fsevents

/*
#cgo LDFLAGS: -framework CoreServices -framework CoreFoundation
#include <CoreServices/CoreServices.h>
#include <dispatch/dispatch.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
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

// Every callback batch is appended to pending as [u64 id][u32 flags][u32 len][path]
// entries and drained by Go, which keeps the history and answers every reader.
#define FILES_PENDING_LIMIT (1024 * 1024)
typedef struct {
 FSEventStreamRef stream;
 dispatch_queue_t queue;
 uint64_t initial;
 // The callback writes a byte to wake_fds[1] after it appends a batch. Go reads
 // wake_fds[0]; both ends are non-blocking.
 int wake_fds[2];
 pthread_mutex_t mu;
 char *pending;
 size_t pending_len;
 size_t pending_cap;
 // A batch did not fit in pending and was dropped: the history has a hole.
 int overflowed;
} FilesWatch;

static void files_append(FilesWatch *watch, size_t count, const char **paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[], size_t need) {
 if (watch->overflowed) return;
 size_t total = watch->pending_len + need;
 if (total > FILES_PENDING_LIMIT) {watch->overflowed = 1;return;}
 if (total > watch->pending_cap) {
  size_t capacity = watch->pending_cap * 2;
  if (capacity < total) capacity = total;
  if (capacity < 4096) capacity = 4096;
  if (capacity > FILES_PENDING_LIMIT) capacity = FILES_PENDING_LIMIT;
  char *grown = realloc(watch->pending, capacity);
  if (!grown) {watch->overflowed = 1;return;}
  watch->pending = grown;
  watch->pending_cap = capacity;
 }
 char *cursor = watch->pending + watch->pending_len;
 for (size_t i = 0; i < count; i++) {
  if (flags[i] & kFSEventStreamEventFlagHistoryDone) continue;
  uint64_t id = ids[i];
  uint32_t entry_flags = flags[i];
  uint32_t length = (uint32_t)strlen(paths[i]);
  memcpy(cursor, &id, 8);cursor += 8;
  memcpy(cursor, &entry_flags, 4);cursor += 4;
  memcpy(cursor, &length, 4);cursor += 4;
  memcpy(cursor, paths[i], length);cursor += length;
 }
 watch->pending_len = total;
}
static void files_callback(ConstFSEventStreamRef stream, void *info, size_t count, void *paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
 FilesWatch *watch=info;
 const char **names=paths;
 size_t kept=0, need=0;
 for (size_t i=0;i<count;i++) {
  if (flags[i] & kFSEventStreamEventFlagHistoryDone) continue;
  kept++;
  need += 16 + strlen(names[i]);
 }
 if (!kept) return;
 pthread_mutex_lock(&watch->mu);
 files_append(watch, count, names, flags, ids, need);
 pthread_mutex_unlock(&watch->mu);
 // A full pipe already holds a pending wake, so a failed write loses nothing.
 char byte=1;
 ssize_t written=write(watch->wake_fds[1],&byte,1);
 (void)written;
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
 pthread_mutex_destroy(&watch->mu);
 free(watch);
}
static FilesWatch *files_start(const char *path, uint64_t since) {
 FilesWatch *watch=calloc(1,sizeof(FilesWatch));
 if (!watch) return NULL;
 if (files_make_pipe(watch->wake_fds) != 0) {free(watch);return NULL;}
 pthread_mutex_init(&watch->mu,NULL);
 watch->initial=since ? since : FSEventsGetCurrentEventId();
 CFStringRef string=CFStringCreateWithCString(NULL,path,kCFStringEncodingUTF8);
 if (!string) {files_abort(watch,0,0);return NULL;}
 CFArrayRef paths=CFArrayCreate(NULL,(const void **)&string,1,&kCFTypeArrayCallBacks);
 FSEventStreamContext context={0,watch,NULL,NULL,NULL};
 watch->stream=FSEventStreamCreate(NULL,files_callback,&context,paths,watch->initial,0.15,kFSEventStreamCreateFlagFileEvents|kFSEventStreamCreateFlagWatchRoot|kFSEventStreamCreateFlagNoDefer);
 CFRelease(paths);CFRelease(string);
 if (!watch->stream) {files_abort(watch,0,0);return NULL;}
 watch->queue=dispatch_queue_create("ibudo.server.files",NULL);
 FSEventStreamSetDispatchQueue(watch->stream,watch->queue);
 if (!FSEventStreamStart(watch->stream)) {files_abort(watch,1,1);return NULL;}
 return watch;
}
static int files_wake_read_fd(FilesWatch *watch) {return watch->wake_fds[0];}
// Hands over everything appended since the last drain; the caller frees it.
static char *files_drain(FilesWatch *watch, size_t *length, int *overflowed) {
 pthread_mutex_lock(&watch->mu);
 char *pending=watch->pending;
 *length=watch->pending_len;
 *overflowed=watch->overflowed;
 watch->pending=NULL;watch->pending_len=0;watch->pending_cap=0;watch->overflowed=0;
 pthread_mutex_unlock(&watch->mu);
 return pending;
}
static void files_barrier(void *unused) {}
// Returns once no callback is running or can start.
static void files_stop(FilesWatch *watch) {
 FSEventStreamStop(watch->stream);FSEventStreamInvalidate(watch->stream);
 dispatch_sync_f(watch->queue,NULL,files_barrier);
 FSEventStreamRelease(watch->stream);dispatch_release(watch->queue);
 watch->stream=NULL;
}
// The read end belongs to Go, which closes it before calling this.
static void files_free(FilesWatch *watch) {
 if (watch->stream) files_stop(watch);
 close(watch->wake_fds[1]);
 pthread_mutex_destroy(&watch->mu);
 free(watch->pending);free(watch);
}
*/
import "C"
import (
	"encoding/binary"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"unsafe"
)

// FSEvents flag values.
const (
	FlagMustScanSubDirs = C.kFSEventStreamEventFlagMustScanSubDirs
	FlagUserDropped     = C.kFSEventStreamEventFlagUserDropped
	FlagKernelDropped   = C.kFSEventStreamEventFlagKernelDropped
	FlagEventIDsWrapped = C.kFSEventStreamEventFlagEventIdsWrapped
	FlagRootChanged     = C.kFSEventStreamEventFlagRootChanged
	FlagMount           = C.kFSEventStreamEventFlagMount
	FlagUnmount         = C.kFSEventStreamEventFlagUnmount
	FlagItemCreated     = C.kFSEventStreamEventFlagItemCreated
	FlagItemRemoved     = C.kFSEventStreamEventFlagItemRemoved
	FlagItemInodeMeta   = C.kFSEventStreamEventFlagItemInodeMetaMod
	FlagItemRenamed     = C.kFSEventStreamEventFlagItemRenamed
	FlagItemModified    = C.kFSEventStreamEventFlagItemModified
	FlagItemChangeOwner = C.kFSEventStreamEventFlagItemChangeOwner
	FlagItemIsDir       = C.kFSEventStreamEventFlagItemIsDir
	FlagItemIsHardlink  = C.kFSEventStreamEventFlagItemIsHardlink
	FlagItemCloned      = C.kFSEventStreamEventFlagItemCloned
)

// WatchResult is what one wait reports. After is the opaque cursor to pass to
// the next wait: see Stream.Cursor. Directories is nil unless the watch collects them: nil asks for
// a full rescan, an empty list carries only a search invalidation. Events and
// Rescan serve in-process readers and are not part of the wire reply.
type WatchResult struct {
	After                  uint64       `json:"after"`
	Changed                bool         `json:"changed"`
	Directories            []string     `json:"directories"`
	InvalidatedDirectories []string     `json:"invalidatedDirectories,omitempty"`
	Events                 []WatchEvent `json:"-"`
	Rescan                 bool         `json:"-"`
}

// What a stream keeps of its events: a reader further behind is told to rescan.
const (
	LogMaxEntries = 4096
	LogMaxBytes   = 512 * 1024
)

// A cursor is the stream's epoch above this many bits of log position.
const CursorPositionBits = 40

// Stream is one FSEventStream, the log of its events and the goroutine that moves one into the
// other. A reader takes the wake channel in the same critical section as its read, so a wake after
// the read is never lost.
type Stream struct {
	watch  *C.FilesWatch
	reader *os.File
	// Epoch tells this stream's cursors from any other stream's: positions only mean something in
	// the log they came from. The owner sets it before handing the stream out; 0 is never used.
	Epoch uint64
	done  chan struct{} // closed when pump has exited

	mu      sync.Mutex
	log     *eventLog
	wake    chan struct{}
	wakeups atomic.Int64
}

// NewDetachedStream is a stream with no FSEvents source: events enter through Apply. For tests.
func NewDetachedStream(maxEntries, maxBytes int) *Stream {
	return &Stream{log: newEventLog(maxEntries, maxBytes), wake: make(chan struct{})}
}

// Evicted counts the events the log dropped from its front to stay within its caps.
func (w *Stream) Evicted() uint64 {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.log.evicted
}

// Wakeups counts the times the stream woke its readers.
func (w *Stream) Wakeups() int64 { return w.wakeups.Load() }

// StartStream watches the directory tree at path, keeping at most maxEntries events and maxBytes
// of their paths. The code is "watch_failed" when FSEvents refuses.
func StartStream(path string, maxEntries, maxBytes int) (*Stream, string) {
	cpath := C.CString(path)
	defer C.free(unsafe.Pointer(cpath))
	watch := C.files_start(cpath, 0)
	if watch == nil {
		return nil, "watch_failed"
	}
	w := &Stream{
		watch:  watch,
		reader: os.NewFile(uintptr(C.files_wake_read_fd(watch)), "files-watch-wake"),
		done:   make(chan struct{}),
		log:    newEventLog(maxEntries, maxBytes),
		wake:   make(chan struct{}),
	}
	go w.pump()
	return w, ""
}

// pump blocks in the runtime's poller, not on a timer, until the callback writes.
func (w *Stream) pump() {
	defer close(w.done)
	buffer := make([]byte, 64)
	for {
		if _, err := w.reader.Read(buffer); err != nil {
			return
		}
		var length C.size_t
		var overflowed C.int
		raw := C.files_drain(w.watch, &length, &overflowed)
		var data []byte
		if raw != nil {
			data = C.GoBytes(unsafe.Pointer(raw), C.int(length))
			C.free(unsafe.Pointer(raw))
		}
		w.Apply(parseEvents(data), overflowed != 0)
	}
}

// parseEvents reads the callback's [id][flags][length][path] entries.
func parseEvents(data []byte) []WatchEvent {
	var events []WatchEvent
	for len(data) >= 16 {
		length := int(binary.NativeEndian.Uint32(data[12:]))
		if len(data) < 16+length {
			break
		}
		events = append(events, WatchEvent{
			ID:    binary.NativeEndian.Uint64(data),
			Flags: binary.NativeEndian.Uint32(data[8:]),
			Path:  string(data[16 : 16+length]),
		})
		data = data[16+length:]
	}
	return events
}

// Apply logs events and wakes the readers. overflowed says events were lost: the log is poisoned.
func (w *Stream) Apply(events []WatchEvent, overflowed bool) {
	if len(events) == 0 && !overflowed {
		return
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	for _, event := range events {
		w.log.add(event)
	}
	if overflowed {
		w.log.poison()
	}
	w.wakeups.Add(1)
	close(w.wake)
	w.wake = make(chan struct{})
}

// Cursor is what a reader at the log position carries between polls. The epoch is never 0, so
// no cursor is the 0 that asks for a baseline, and a newer stream's cursors are larger.
func (w *Stream) Cursor(position uint64) uint64 {
	return w.Epoch<<CursorPositionBits | position&(1<<CursorPositionBits-1)
}

// CurrentCursor is the cursor of a reader that has seen everything logged so far.
func (w *Stream) CurrentCursor() uint64 {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.Cursor(w.log.position())
}

// Read answers for one reader and returns the channel that closes at the next
// event, taken together so no event falls between them. A cursor from another stream says
// nothing about this log, so its reader rescans.
func (w *Stream) Read(v View, after uint64) (WatchResult, <-chan struct{}) {
	w.mu.Lock()
	defer w.mu.Unlock()
	if after>>CursorPositionBits != w.Epoch {
		return WatchResult{After: w.Cursor(w.log.position()), Changed: true, Rescan: true}, w.wake
	}
	result := w.log.read(v, after&(1<<CursorPositionBits-1))
	result.After = w.Cursor(result.After)
	return result, w.wake
}

// FollowPosition is how many events the stream has logged.
func (w *Stream) FollowPosition() uint64 {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.log.position()
}

// Follow answers for a follower that tracks its place by position, with the wake channel taken in
// the same critical section as the read.
func (w *Stream) Follow(position uint64) (events []WatchEvent, next uint64, rescan bool, wake <-chan struct{}) {
	w.mu.Lock()
	defer w.mu.Unlock()
	events, rescan = w.log.since(position)
	return events, w.log.position(), rescan, w.wake
}

// IsPoisoned reports whether the log lost events or the root changed: every reader must rescan.
func (w *Stream) IsPoisoned() bool {
	w.mu.Lock()
	defer w.mu.Unlock()
	return w.log.poisoned
}

// Destroy stops the stream and frees what it holds. The stream is unusable after.
func (w *Stream) Destroy() {
	if w.watch == nil {
		return
	}
	C.files_stop(w.watch)
	w.reader.Close() // ends pump
	<-w.done
	C.files_free(w.watch)
	w.watch = nil
}

// DiskPath spells path the way FSEvents reports it (the case on disk). It keeps
// symlink components, so resolve them first.
func DiskPath(path string) string { return filesWatchDiskPath(path) }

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
