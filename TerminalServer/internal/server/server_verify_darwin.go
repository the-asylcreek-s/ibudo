package server

/*
#cgo LDFLAGS: -framework Security -framework CoreFoundation
#include <Security/Security.h>
#include <CoreFoundation/CoreFoundation.h>
#include <string.h>

// Returns 0 when the bundle is validly signed; hash then holds its code directory hash.
static int server_verify_bundle(const char *path, unsigned char *hash, int capacity, int *hashSize) {
 CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), true);
 SecStaticCodeRef code = NULL;
 CFDictionaryRef info = NULL;
 int status = -1;
 *hashSize = 0;
 if (!url) return status;
 status = SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, &code);
 if (status != errSecSuccess) goto done;
 status = SecStaticCodeCheckValidity(code, kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode, NULL);
 if (status != errSecSuccess) goto done;
 status = SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info);
 if (status != errSecSuccess) goto done;
 CFTypeRef value = CFDictionaryGetValue(info, kSecCodeInfoUnique);
 status = -1;
 if (value && CFGetTypeID(value) == CFDataGetTypeID() && CFDataGetLength((CFDataRef)value) <= capacity) {
  *hashSize = (int)CFDataGetLength((CFDataRef)value);
  memcpy(hash, CFDataGetBytePtr((CFDataRef)value), *hashSize);
  status = 0;
 }
 done:
 if (info) CFRelease(info);
 if (code) CFRelease(code);
 CFRelease(url);
 return status;
}
*/
import "C"

import (
	"encoding/hex"
	"fmt"
	"unsafe"
)

// bundleSignatureHash checks the bundle's seal, strictly and for every architecture and
// nested code, and returns its code directory hash (hex).
func bundleSignatureHash(bundle string) (string, error) {
	path := C.CString(bundle)
	defer C.free(unsafe.Pointer(path))
	var hash [64]C.uchar
	var size C.int
	if status := C.server_verify_bundle(path, &hash[0], C.int(len(hash)), &size); status != 0 {
		return "", fmt.Errorf("code signature check failed (status %d): %s", int(status), bundle)
	}
	return hex.EncodeToString(C.GoBytes(unsafe.Pointer(&hash[0]), size)), nil
}

// verifyBundleSignature requires a valid bundle whose code directory hash is wantHash (hex).
func verifyBundleSignature(bundle, wantHash string) error {
	got, err := bundleSignatureHash(bundle)
	if err != nil {
		return err
	}
	if got != wantHash {
		return fmt.Errorf("code signature hash %s is not the expected %s", got, wantHash)
	}
	return nil
}
