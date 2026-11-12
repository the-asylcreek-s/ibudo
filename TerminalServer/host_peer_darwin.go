package main

/*
#cgo LDFLAGS: -framework Security -framework CoreFoundation
#include <Security/Security.h>
#include <CoreFoundation/CoreFoundation.h>
#include <bsm/audit.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>

static int host_same_executable(CFDictionaryRef a, CFDictionaryRef b) {
 CFURLRef left = (CFURLRef)CFDictionaryGetValue(a, kSecCodeInfoMainExecutable);
 CFURLRef right = (CFURLRef)CFDictionaryGetValue(b, kSecCodeInfoMainExecutable);
 if (!left || !right || CFGetTypeID(left) != CFURLGetTypeID() || CFGetTypeID(right) != CFURLGetTypeID()) return 0;
 char leftPath[PATH_MAX], rightPath[PATH_MAX], leftReal[PATH_MAX], rightReal[PATH_MAX];
 if (!CFURLGetFileSystemRepresentation(left, true, (UInt8 *)leftPath, sizeof(leftPath)) ||
     !CFURLGetFileSystemRepresentation(right, true, (UInt8 *)rightPath, sizeof(rightPath))) return 0;
 return realpath(leftPath, leftReal) && realpath(rightPath, rightReal) && strcmp(leftReal, rightReal) == 0;
}

static int host_direct_owner_gui(int fd, const char *bundle) {
 audit_token_t token;
 socklen_t size = sizeof(token);
 if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) != 0 || size != sizeof(token)) return 0;
 CFDataRef audit = NULL;
 CFDictionaryRef attributes = NULL, actualInfo = NULL, expectedInfo = NULL;
 CFURLRef expectedURL = NULL;
 SecCodeRef actual = NULL;
 SecStaticCodeRef expected = NULL;
 int allowed = 0;
 audit = CFDataCreate(NULL, (const UInt8 *)&token, sizeof(token));
 if (!audit) goto done;
 const void *keys[] = { kSecGuestAttributeAudit };
 const void *values[] = { audit };
 attributes = CFDictionaryCreate(NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
 if (!attributes || SecCodeCopyGuestWithAttributes(NULL, attributes, kSecCSDefaultFlags, &actual) != errSecSuccess) goto done;
 if (SecCodeCheckValidity(actual, kSecCSDefaultFlags, NULL) != errSecSuccess) goto done;
 expectedURL = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)bundle, strlen(bundle), true);
 if (!expectedURL || SecStaticCodeCreateWithPath(expectedURL, kSecCSDefaultFlags, &expected) != errSecSuccess) goto done;
 if (SecStaticCodeCheckValidity(expected, kSecCSStrictValidate | kSecCSDoNotValidateResources, NULL) != errSecSuccess) goto done;
 if (SecCodeCopySigningInformation((SecStaticCodeRef)actual, kSecCSSigningInformation, &actualInfo) != errSecSuccess ||
     SecCodeCopySigningInformation(expected, kSecCSSigningInformation, &expectedInfo) != errSecSuccess) goto done;
 CFDataRef actualHash = (CFDataRef)CFDictionaryGetValue(actualInfo, kSecCodeInfoUnique);
 CFDataRef expectedHash = (CFDataRef)CFDictionaryGetValue(expectedInfo, kSecCodeInfoUnique);
 allowed = actualHash && expectedHash && CFGetTypeID(actualHash) == CFDataGetTypeID() && CFGetTypeID(expectedHash) == CFDataGetTypeID() &&
   CFEqual(actualHash, expectedHash) && host_same_executable(actualInfo, expectedInfo);
 done:
 if (expectedInfo) CFRelease(expectedInfo);
 if (actualInfo) CFRelease(actualInfo);
 if (expected) CFRelease(expected);
 if (actual) CFRelease(actual);
 if (expectedURL) CFRelease(expectedURL);
 if (attributes) CFRelease(attributes);
 if (audit) CFRelease(audit);
 return allowed;
}
*/
import "C"

import (
	"net"
	"unsafe"
)

// LOCAL_PEERTOKEN identifies the socket owner, not each message sender. Evaluate
// after the complete bounded request; native clients use private, non-inherited
// sockets. This does not claim to resist code injected into the authorized GUI.
func authenticateHostPeer(conn net.Conn) hostPeerAuthorization {
	return verifyHostPeer(conn, containingOwnerGUI())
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
	path := C.CString(bundle)
	defer C.free(unsafe.Pointer(path))
	allowed := false
	if err = raw.Control(func(fd uintptr) { allowed = C.host_direct_owner_gui(C.int(fd), path) != 0 }); err != nil {
		allowed = false
	}
	return hostPeerAuthorization{directOwnerGUI: allowed}
}
