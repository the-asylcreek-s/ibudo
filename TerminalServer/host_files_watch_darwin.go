package main

/*
#cgo LDFLAGS: -framework CoreServices -framework CoreFoundation
#include <CoreServices/CoreServices.h>
#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/param.h>

static char *files_disk_name(const char *path) {
 struct attrlist attrs = {.bitmapcount = ATTR_BIT_MAP_COUNT, .commonattr = ATTR_CMN_NAME};
 struct { uint32_t length; attrreference_t name; char buffer[MAXPATHLEN]; } result;
 if (getattrlist(path, &attrs, &result, sizeof(result), FSOPT_NOFOLLOW) != 0) return NULL;
 return strdup((char *)&result.name + result.name.attr_dataoffset);
}

typedef struct { FSEventStreamRef stream; dispatch_queue_t queue; _Atomic uint64_t revision; _Atomic int changed; char *target; char *alias; } FilesWatch;
static int files_implicates(const char *path, const char *target) {
 if (!target) return 0;
 size_t length=strlen(path);
 return strcmp(path,target)==0 || (strncmp(path,target,length)==0 && target[length]=='/');
}
static void files_callback(ConstFSEventStreamRef stream, void *info, size_t count, void *paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
 FilesWatch *watch=info;
 for (size_t i=0;i<count;i++) {
  if (!(flags[i]&kFSEventStreamEventFlagHistoryDone)) {
   atomic_store(&watch->revision,ids[i]);
   const char *path=((const char **)paths)[i];
   if (!watch->target || files_implicates(path,watch->target) || files_implicates(path,watch->alias)) {
    atomic_store(&watch->changed,1);
   }
  }
 }
}
static FilesWatch *files_start(const char *path, const char *target, const char *alias, uint64_t since, const char **excluded, int excluded_count) {
 FilesWatch *watch=calloc(1,sizeof(FilesWatch));
 if (target && target[0]) watch->target=strdup(target);
 if (alias && alias[0]) watch->alias=strdup(alias);
 uint64_t initial=since ? since : FSEventsGetCurrentEventId();
 atomic_store(&watch->revision,initial);
 CFStringRef string=CFStringCreateWithCString(NULL,path,kCFStringEncodingUTF8);
 if (!string) {free(watch->target);free(watch->alias);free(watch);return NULL;}
 CFArrayRef paths=CFArrayCreate(NULL,(const void **)&string,1,&kCFTypeArrayCallBacks);
 FSEventStreamContext context={0,watch,NULL,NULL,NULL};
 watch->stream=FSEventStreamCreate(NULL,files_callback,&context,paths,initial,0.15,kFSEventStreamCreateFlagFileEvents|kFSEventStreamCreateFlagWatchRoot|kFSEventStreamCreateFlagNoDefer);
 CFRelease(paths);CFRelease(string);
 if (!watch->stream) {free(watch->target);free(watch->alias);free(watch);return NULL;}
 if (excluded_count) {
  CFMutableArrayRef exclusions=CFArrayCreateMutable(NULL,excluded_count,&kCFTypeArrayCallBacks);
  for (int i=0;i<excluded_count;i++) {
   CFStringRef exclusion=CFStringCreateWithCString(NULL,excluded[i],kCFStringEncodingUTF8);
   if (exclusion) {CFArrayAppendValue(exclusions,exclusion);CFRelease(exclusion);}
  }
  Boolean applied=FSEventStreamSetExclusionPaths(watch->stream,exclusions);
  CFRelease(exclusions);
  if (!applied) {FSEventStreamInvalidate(watch->stream);FSEventStreamRelease(watch->stream);free(watch->target);free(watch->alias);free(watch);return NULL;}
 }
 watch->queue=dispatch_queue_create("ibudo.server.files",NULL);
 FSEventStreamSetDispatchQueue(watch->stream,watch->queue);
 if (!FSEventStreamStart(watch->stream)) {FSEventStreamInvalidate(watch->stream);FSEventStreamRelease(watch->stream);dispatch_release(watch->queue);free(watch->target);free(watch->alias);free(watch);return NULL;}
 return watch;
}
static int files_changed(FilesWatch *watch) {return atomic_load(&watch->changed);}
static void files_barrier(void *unused) {}
typedef struct { uint64_t revision; int changed; } FilesWatchResult;
static FilesWatchResult files_stop(FilesWatch *watch) {
 FSEventStreamStop(watch->stream);FSEventStreamInvalidate(watch->stream);
 dispatch_sync_f(watch->queue,NULL,files_barrier);
 FilesWatchResult result={atomic_load(&watch->revision),atomic_load(&watch->changed)};
 FSEventStreamRelease(watch->stream);dispatch_release(watch->queue);free(watch->target);free(watch->alias);free(watch);
 return result;
}
*/
import "C"
import (
	"context"
	"path/filepath"
	"time"
	"unsafe"
)

func waitHostFiles(ctx context.Context, path string, after uint64) (any, string) {
	return waitHostFilesTarget(ctx, path, "", "", after, nil)
}

func waitHostFilesTarget(ctx context.Context, path, target, alias string, after uint64, exclusions []string) (any, string) {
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
	watch := C.files_start(cpath, ctarget, calias, C.uint64_t(after), unsafe.SliceData(cexclusions), C.int(len(cexclusions)))
	if watch == nil {
		return nil, "watch_failed"
	}
	defer func() {
		if watch != nil {
			C.files_stop(watch)
		}
	}()
	finish := func() (any, string) {
		snapshot := C.files_stop(watch)
		watch = nil
		return struct {
			After   uint64 `json:"after"`
			Changed bool   `json:"changed"`
		}{uint64(snapshot.revision), snapshot.changed != 0}, ""
	}
	deadline := time.NewTimer(24 * time.Second)
	defer deadline.Stop()
	tick := time.NewTicker(50 * time.Millisecond)
	defer tick.Stop()
	for {
		changed := C.files_changed(watch) != 0
		// First wait returns the baseline immediately. Subsequent waits replay from
		// the OS event cursor so changes between service connections are not lost.
		if after == 0 || changed {
			return finish()
		}
		select {
		case <-ctx.Done():
			return nil, "cancelled"
		case <-deadline.C:
			return finish()
		case <-tick.C:
		}
	}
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
