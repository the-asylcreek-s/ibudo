package server

/*
#cgo LDFLAGS: -framework Security -framework CoreFoundation
#include <Security/Security.h>
#include <CoreFoundation/CoreFoundation.h>
#include <bsm/audit.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <string.h>
#include <stdlib.h>

typedef struct {
 char identifier[256];
 char team[64];
 unsigned char hash[64];
 int hashSize;
 int hardening;
} host_self_info;

// 1 unless the signed plist holds an explicit boolean false.
static int host_marker_requires_hardening(CFDictionaryRef plist) {
 if (!plist || CFGetTypeID(plist) != CFDictionaryGetTypeID()) return 1;
 CFTypeRef value = CFDictionaryGetValue(plist, CFSTR("IbudoOwnerRequiresHardenedRuntime"));
 return !(value && CFGetTypeID(value) == CFBooleanGetTypeID() && !CFBooleanGetValue((CFBooleanRef)value));
}

static int host_marker_from_bytes(const void *bytes, long size) {
 CFDataRef data = CFDataCreate(NULL, bytes, size);
 if (!data) return 1;
 CFPropertyListRef plist = CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL);
 CFRelease(data);
 int required = host_marker_requires_hardening((CFDictionaryRef)plist);
 if (plist) CFRelease(plist);
 return required;
}

// An absent value is fine; a present value that is not a string is a failure.
static int host_copy_string(CFDictionaryRef info, CFStringRef key, char *out, size_t size) {
 CFTypeRef value = CFDictionaryGetValue(info, key);
 if (!value) return 1;
 return CFGetTypeID(value) == CFStringGetTypeID() &&
   CFStringGetCString((CFStringRef)value, out, size, kCFStringEncodingUTF8);
}

static int host_self_signature(host_self_info *out) {
 SecCodeRef self = NULL;
 CFDictionaryRef info = NULL;
 int ok = 0;
 memset(out, 0, sizeof(*out));
 out->hardening = 1;
 if (SecCodeCopySelf(kSecCSDefaultFlags, &self) != errSecSuccess) goto done;
 // SecCodeCopySigningInformation reads the bundle on disk. If it was swapped after launch,
 // the values would describe other code than the one running, so require a match first.
 if (SecCodeCheckValidity(self, kSecCSDefaultFlags, NULL) != errSecSuccess) goto done;
 if (SecCodeCopySigningInformation((SecStaticCodeRef)self, kSecCSSigningInformation, &info) != errSecSuccess) goto done;
 if (!host_copy_string(info, kSecCodeInfoIdentifier, out->identifier, sizeof(out->identifier))) goto done;
 if (!host_copy_string(info, kSecCodeInfoTeamIdentifier, out->team, sizeof(out->team))) goto done;
 CFTypeRef hash = CFDictionaryGetValue(info, kSecCodeInfoUnique);
 if (hash && CFGetTypeID(hash) == CFDataGetTypeID() && CFDataGetLength((CFDataRef)hash) <= sizeof(out->hash)) {
  out->hashSize = (int)CFDataGetLength((CFDataRef)hash);
  memcpy(out->hash, CFDataGetBytePtr((CFDataRef)hash), out->hashSize);
 }
 out->hardening = host_marker_requires_hardening((CFDictionaryRef)CFDictionaryGetValue(info, kSecCodeInfoPList));
 ok = 1;
 done:
 if (info) CFRelease(info);
 if (self) CFRelease(self);
 return ok;
}

static SecRequirementRef host_compile_requirement(const char *text) {
 CFStringRef string = CFStringCreateWithCString(NULL, text, kCFStringEncodingUTF8);
 SecRequirementRef requirement = NULL;
 if (!string) return NULL;
 if (SecRequirementCreateWithString(string, kSecCSDefaultFlags, &requirement) != errSecSuccess) requirement = NULL;
 CFRelease(string);
 return requirement;
}

// Any error or malformed value is a refusal; only an absent or false entitlement passes.
static int host_task_allow_absent_or_false(CFTypeRef value) {
 if (!value) return 1;
 return CFGetTypeID(value) == CFBooleanGetTypeID() && !CFBooleanGetValue((CFBooleanRef)value);
}

static int host_hardened_caller(CFDictionaryRef info, audit_token_t token) {
 CFStringRef key = CFSTR("com.apple.security.get-task-allow");
 CFNumberRef flagsValue = CFDictionaryGetValue(info, kSecCodeInfoFlags);
 SInt32 flags = 0;
 if (!flagsValue || CFGetTypeID(flagsValue) != CFNumberGetTypeID() ||
   !CFNumberGetValue(flagsValue, kCFNumberSInt32Type, &flags) || !(flags & kSecCodeSignatureRuntime)) return 0;
 CFTypeRef entitlements = CFDictionaryGetValue(info, kSecCodeInfoEntitlementsDict);
 if (entitlements) {
  return CFGetTypeID(entitlements) == CFDictionaryGetTypeID() &&
    host_task_allow_absent_or_false(CFDictionaryGetValue((CFDictionaryRef)entitlements, key));
 }
 // No dictionary: ask the task to tell "absent" (no value, no error) from "unreadable".
 SecTaskRef task = SecTaskCreateWithAuditToken(NULL, token);
 if (!task) return 0;
 CFErrorRef error = NULL;
 CFTypeRef value = SecTaskCopyValueForEntitlement(task, key, &error);
 int ok = !error && host_task_allow_absent_or_false(value);
 if (value) CFRelease(value);
 if (error) CFRelease(error);
 CFRelease(task);
 return ok;
}

static int host_signed_owner(int fd, SecRequirementRef requirement, int hardened) {
 audit_token_t token;
 socklen_t size = sizeof(token);
 if (!requirement || getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) != 0 || size != sizeof(token)) return 0;
 CFDataRef audit = NULL;
 CFDictionaryRef attributes = NULL, info = NULL;
 SecCodeRef guest = NULL;
 int allowed = 0;
 audit = CFDataCreate(NULL, (const UInt8 *)&token, sizeof(token));
 if (!audit) goto done;
 const void *keys[] = { kSecGuestAttributeAudit };
 const void *values[] = { audit };
 attributes = CFDictionaryCreate(NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
 if (!attributes || SecCodeCopyGuestWithAttributes(NULL, attributes, kSecCSDefaultFlags, &guest) != errSecSuccess) goto done;
 if (SecCodeCheckValidity(guest, kSecCSDefaultFlags, requirement) != errSecSuccess) goto done;
 if (!hardened) { allowed = 1; goto done; }
 if (SecCodeCopySigningInformation((SecStaticCodeRef)guest, kSecCSSigningInformation, &info) != errSecSuccess) goto done;
 allowed = host_hardened_caller(info, token);
 done:
 if (info) CFRelease(info);
 if (guest) CFRelease(guest);
 if (attributes) CFRelease(attributes);
 if (audit) CFRelease(audit);
 return allowed;
}
*/
import "C"

import (
	"encoding/hex"
	"net"
	"strings"
	"sync"
	"unsafe"
)

const serverIdentifierSuffix = ".terminal-server"

type selfInfo struct {
	identifier, team, hash string
	hardening              bool
	ok                     bool
}

func readSelfInfo() selfInfo {
	var info C.host_self_info
	if C.host_self_signature(&info) == 0 {
		return selfInfo{}
	}
	return selfInfo{
		identifier: C.GoString(&info.identifier[0]),
		team:       C.GoString(&info.team[0]),
		hash:       hex.EncodeToString(C.GoBytes(unsafe.Pointer(&info.hash[0]), info.hashSize)),
		hardening:  info.hardening != 0,
		ok:         true,
	}
}

var processSelfInfo = sync.OnceValue(readSelfInfo)

// selfSignature reports this process's own code signature. team is "" for ad hoc or
// unsigned code. hash is the code directory hash (kSecCodeInfoUnique), hex encoded,
// and "" when it cannot be read. ok is false when the signature could not be read or the
// running code does not match the files on disk; the other values are then empty, which
// is different from an ad hoc build (ok, empty team).
func selfSignature() (identifier, team, hash string, ok bool) {
	info := processSelfInfo()
	return info.identifier, info.team, info.hash, info.ok
}

// hardeningRequiredFromPlist applies the IbudoOwnerRequiresHardenedRuntime marker to
// plist data: only an explicit boolean false turns hardening off.
func hardeningRequiredFromPlist(plist []byte) bool {
	if len(plist) == 0 {
		return true
	}
	return C.host_marker_from_bytes(unsafe.Pointer(&plist[0]), C.long(len(plist))) != 0
}

type ownerMode int

const (
	ownerRefuse ownerMode = iota
	ownerLegacy
	ownerSigned
)

type ownerPolicy struct {
	mode        ownerMode
	hardened    bool
	requirement C.SecRequirementRef
}

func safeSigningValue(value string) bool {
	if value == "" {
		return false
	}
	for _, r := range value {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '.' || r == '-') {
			return false
		}
	}
	return true
}

// ownerRequirementText is empty when either value cannot be placed in a requirement.
func ownerRequirementText(appID, team string) string {
	if !safeSigningValue(appID) || !safeSigningValue(team) {
		return ""
	}
	return `identifier "` + appID + `" and anchor apple generic and certificate leaf[subject.OU] = "` + team + `"`
}

// compileRequirement returns 0 when text is not a valid requirement.
func compileRequirement(text string) C.SecRequirementRef {
	cText := C.CString(text)
	defer C.free(unsafe.Pointer(cText))
	return C.host_compile_requirement(cText)
}

func releaseRequirement(requirement C.SecRequirementRef) {
	if requirement != 0 {
		C.CFRelease(C.CFTypeRef(requirement))
	}
}

func compileOwnerRequirement(appID, team string) C.SecRequirementRef {
	text := ownerRequirementText(appID, team)
	if text == "" {
		return 0
	}
	return compileRequirement(text)
}

func buildOwnerPolicy(self selfInfo) ownerPolicy {
	if !self.ok {
		return ownerPolicy{}
	}
	if self.team == "" {
		return ownerPolicy{mode: ownerLegacy}
	}
	appID, found := strings.CutSuffix(self.identifier, serverIdentifierSuffix)
	if !found {
		return ownerPolicy{}
	}
	requirement := compileOwnerRequirement(appID, self.team)
	if requirement == 0 {
		return ownerPolicy{}
	}
	return ownerPolicy{mode: ownerSigned, hardened: self.hardening, requirement: requirement}
}

var processOwnerPolicy = sync.OnceValue(func() ownerPolicy { return buildOwnerPolicy(processSelfInfo()) })

// LOCAL_PEERTOKEN identifies the socket owner, not each message sender.
func verifySignedPeer(conn net.Conn, requirement C.SecRequirementRef, hardened bool) bool {
	unix, ok := conn.(*net.UnixConn)
	if !ok {
		return false
	}
	raw, err := unix.SyscallConn()
	if err != nil {
		return false
	}
	allowed := false
	if err = raw.Control(func(fd uintptr) { allowed = C.host_signed_owner(C.int(fd), requirement, boolToInt(hardened)) != 0 }); err != nil {
		return false
	}
	return allowed
}

func boolToInt(value bool) C.int {
	if value {
		return 1
	}
	return 0
}
