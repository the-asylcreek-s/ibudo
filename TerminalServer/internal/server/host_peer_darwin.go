package server

/*
#cgo LDFLAGS: -framework Security -framework CoreFoundation
#include <Security/Security.h>
#include <CoreFoundation/CoreFoundation.h>
#include <bsm/audit.h>
#include <libproc.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>

typedef struct {
 unsigned char hash[64];
 CFIndex hashSize;
 char executable[PATH_MAX];
} host_gui_identity;

static int host_executable_path(CFDictionaryRef info, char *path) {
 CFURLRef url = (CFURLRef)CFDictionaryGetValue(info, kSecCodeInfoMainExecutable);
 char raw[PATH_MAX];
 return url && CFGetTypeID(url) == CFURLGetTypeID() &&
   CFURLGetFileSystemRepresentation(url, true, (UInt8 *)raw, sizeof(raw)) && realpath(raw, path);
}

static int host_bundle_executable(const void *bytes, long size, char *name) {
 CFDataRef data = CFDataCreate(NULL, bytes, size);
 if (!data) return 0;
 CFPropertyListRef plist = CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL);
 CFRelease(data);
 int ok = 0;
 if (plist && CFGetTypeID(plist) == CFDictionaryGetTypeID()) {
  CFStringRef value = CFDictionaryGetValue((CFDictionaryRef)plist, CFSTR("CFBundleExecutable"));
  ok = value && CFGetTypeID(value) == CFStringGetTypeID() && CFStringGetCString(value, name, PATH_MAX, kCFStringEncodingUTF8);
 }
 if (plist) CFRelease(plist);
 return ok;
}

static int host_validate_expected_gui(const char *bundle, host_gui_identity *identity) {
 CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)bundle, strlen(bundle), true);
 SecStaticCodeRef code = NULL;
 CFDictionaryRef info = NULL;
 int ok = 0;
 if (!url || SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &code) != errSecSuccess) goto done;
 if (SecStaticCodeCheckValidity(code, kSecCSStrictValidate | kSecCSDoNotValidateResources, NULL) != errSecSuccess) goto done;
 if (SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info) != errSecSuccess) goto done;
 CFDataRef hash = (CFDataRef)CFDictionaryGetValue(info, kSecCodeInfoUnique);
 if (!hash || CFGetTypeID(hash) != CFDataGetTypeID() || CFDataGetLength(hash) <= 0 || CFDataGetLength(hash) > sizeof(identity->hash)) goto done;
 identity->hashSize = CFDataGetLength(hash);
 memcpy(identity->hash, CFDataGetBytePtr(hash), identity->hashSize);
 ok = host_executable_path(info, identity->executable);
 done:
 if (info) CFRelease(info);
 if (code) CFRelease(code);
 if (url) CFRelease(url);
 return ok;
}

static int host_direct_owner_gui(int fd, const host_gui_identity *expected) {
 audit_token_t token;
 socklen_t size = sizeof(token);
 if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) != 0 || size != sizeof(token)) return 0;
 CFDataRef audit = NULL;
 CFDictionaryRef attributes = NULL, actualInfo = NULL;
 SecCodeRef actual = NULL;
 int allowed = 0;
 audit = CFDataCreate(NULL, (const UInt8 *)&token, sizeof(token));
 if (!audit) goto done;
 const void *keys[] = { kSecGuestAttributeAudit };
 const void *values[] = { audit };
 attributes = CFDictionaryCreate(NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
 if (!attributes || SecCodeCopyGuestWithAttributes(NULL, attributes, kSecCSDefaultFlags, &actual) != errSecSuccess) goto done;
 if (SecCodeCheckValidity(actual, kSecCSDefaultFlags, NULL) != errSecSuccess) goto done;
 if (SecCodeCopySigningInformation((SecStaticCodeRef)actual, kSecCSSigningInformation, &actualInfo) != errSecSuccess) goto done;
 CFDataRef actualHash = (CFDataRef)CFDictionaryGetValue(actualInfo, kSecCodeInfoUnique);
 char actualPath[PATH_MAX];
 allowed = actualHash && CFGetTypeID(actualHash) == CFDataGetTypeID() &&
   CFDataGetLength(actualHash) == expected->hashSize &&
   memcmp(CFDataGetBytePtr(actualHash), expected->hash, expected->hashSize) == 0 &&
   host_executable_path(actualInfo, actualPath) && strcmp(actualPath, expected->executable) == 0;
 done:
 if (actualInfo) CFRelease(actualInfo);
 if (actual) CFRelease(actual);
 if (attributes) CFRelease(attributes);
 if (audit) CFRelease(audit);
 return allowed;
}
*/
import "C"

import (
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"unsafe"
)

type hostGUIIdentity = C.host_gui_identity

type hostGUIFileKey struct {
	device            int32
	inode             uint64
	size              int64
	modified, changed syscall.Timespec
}

// Executable and plist metadata detect replacement, in-place writes, and a changed
// executable name; resolved paths also detect symlink retargeting. Strict
// validation also inspects _CodeSignature entries, so its metadata is keyed too.
type hostGUIBundleKey struct {
	bundle, executable               string
	binary, plist, sealDir, resource hostGUIFileKey
}

func hostGUIStat(path string) (hostGUIFileKey, bool) {
	key, mode, ok := hostGUIStatAny(path)
	return key, ok && mode == syscall.S_IFREG
}

// A missing optional path yields a zero key; its later creation changes the key.
func hostGUIStatAny(path string) (hostGUIFileKey, uint16, bool) {
	var stat syscall.Stat_t
	if syscall.Stat(path, &stat) != nil {
		return hostGUIFileKey{}, 0, false
	}
	return hostGUIFileKey{stat.Dev, stat.Ino, stat.Size, stat.Mtimespec, stat.Ctimespec}, stat.Mode & syscall.S_IFMT, true
}

func expectedGUIBundleKey(bundle string) (hostGUIBundleKey, bool) {
	bundle, err := filepath.Abs(bundle)
	if err != nil {
		return hostGUIBundleKey{}, false
	}
	bundle, err = filepath.EvalSymlinks(bundle)
	if err != nil {
		return hostGUIBundleKey{}, false
	}
	plistPath := filepath.Join(bundle, "Contents", "Info.plist")
	plistKey, ok := hostGUIStat(plistPath)
	if !ok {
		return hostGUIBundleKey{}, false
	}
	data, err := os.ReadFile(plistPath)
	if err != nil || len(data) == 0 {
		return hostGUIBundleKey{}, false
	}
	var name [C.PATH_MAX]C.char
	if C.host_bundle_executable(unsafe.Pointer(&data[0]), C.long(len(data)), &name[0]) == 0 {
		return hostGUIBundleKey{}, false
	}
	executableName := C.GoString(&name[0])
	if executableName == "" || executableName == "." || executableName == ".." || strings.Contains(executableName, "/") {
		return hostGUIBundleKey{}, false
	}
	executable, err := filepath.EvalSymlinks(filepath.Join(bundle, "Contents", "MacOS", executableName))
	if err != nil {
		return hostGUIBundleKey{}, false
	}
	binaryKey, ok := hostGUIStat(executable)
	sealDir, _, _ := hostGUIStatAny(filepath.Join(bundle, "Contents", "_CodeSignature"))
	resource, _, _ := hostGUIStatAny(filepath.Join(bundle, "Contents", "_CodeSignature", "CodeResources"))
	return hostGUIBundleKey{bundle, executable, binaryKey, plistKey, sealDir, resource}, ok
}

type hostGUIValidationCache struct {
	mu       sync.Mutex
	key      hostGUIBundleKey
	identity hostGUIIdentity
	valid    bool
}

func validateExpectedGUI(bundle string) (hostGUIIdentity, bool) {
	path := C.CString(bundle)
	defer C.free(unsafe.Pointer(path))
	var identity hostGUIIdentity
	ok := C.host_validate_expected_gui(path, &identity) != 0
	return identity, ok
}

func (cache *hostGUIValidationCache) expected(bundle string, validate func(string) (hostGUIIdentity, bool)) (hostGUIIdentity, bool) {
	cache.mu.Lock()
	defer cache.mu.Unlock()
	key, ok := expectedGUIBundleKey(bundle)
	if !ok {
		cache.valid = false
		return C.host_gui_identity{}, false
	}
	if cache.valid && key == cache.key {
		return cache.identity, true
	}
	cache.valid = false
	identity, ok := validate(bundle)
	if !ok {
		return C.host_gui_identity{}, false
	}
	// Re-stat after validation so a concurrent bundle replacement cannot seed the cache.
	after, ok := expectedGUIBundleKey(bundle)
	if !ok || key != after || C.GoString(&identity.executable[0]) != key.executable {
		return C.host_gui_identity{}, false
	}
	cache.key, cache.identity, cache.valid = key, identity, true
	return identity, true
}

var ownerGUICache hostGUIValidationCache

// Return zero if the kernel cannot identify the peer.
func localPeerPID(conn *net.UnixConn) int {
	raw, err := conn.SyscallConn()
	if err != nil {
		return 0
	}
	var pid int
	if err := raw.Control(func(fd uintptr) {
		if peerPID, err := syscall.GetsockoptInt(int(fd), C.SOL_LOCAL, C.LOCAL_PEERPID); err == nil {
			pid = peerPID
		}
	}); err != nil {
		return 0
	}
	return pid
}

func localProcessExecutable(pid int) string {
	var path [C.PROC_PIDPATHINFO_MAXSIZE]C.char
	if C.proc_pidpath(C.int(pid), unsafe.Pointer(&path[0]), C.uint32_t(len(path))) <= 0 {
		return ""
	}
	return C.GoString(&path[0])
}

// LOCAL_PEERTOKEN identifies the socket owner, not each message sender. Evaluate
// after the complete bounded request; native clients use private, non-inherited
// sockets. This does not claim to resist code injected into the authorized GUI.
//
// A server with a Team ID is recognised by its signature (see ownerPolicy); an ad hoc
// or unsigned server keeps the rule that the GUI contains the server.
func authenticateHostPeer(conn net.Conn) hostPeerAuthorization {
	policy := processOwnerPolicy()
	switch policy.mode {
	case ownerLegacy:
		return verifyHostPeer(conn, containingOwnerGUI())
	case ownerSigned:
		return hostPeerAuthorization{directOwnerGUI: verifySignedPeer(conn, policy.requirement, policy.hardened)}
	}
	return hostPeerAuthorization{}
}

func verifyHostPeer(conn net.Conn, bundle string) hostPeerAuthorization {
	if bundle == "" {
		return hostPeerAuthorization{}
	}
	unix, ok := conn.(*net.UnixConn)
	if !ok {
		return hostPeerAuthorization{}
	}
	raw, err := unix.SyscallConn()
	if err != nil {
		return hostPeerAuthorization{}
	}
	identity, ok := ownerGUICache.expected(bundle, validateExpectedGUI)
	if !ok {
		return hostPeerAuthorization{}
	}
	allowed := false
	if err = raw.Control(func(fd uintptr) { allowed = C.host_direct_owner_gui(C.int(fd), &identity) != 0 }); err != nil {
		allowed = false
	}
	return hostPeerAuthorization{directOwnerGUI: allowed}
}
