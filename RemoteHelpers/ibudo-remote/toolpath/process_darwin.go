//go:build darwin

package toolpath

import (
	"bytes"
	"errors"
	"syscall"
	"unsafe"
)

const (
	procInfoCallPIDInfo = 2  // PROC_INFO_CALL_PIDINFO
	procPIDPathInfo     = 11 // PROC_PIDPATHINFO
	procPIDPathMaxSize  = 4 * 1024
)

// processExecutable asks the kernel for the process's vnode path, as proc_pidpath does. Unlike
// KERN_PROCARGS2 it resolves symlinks, so it names the binary the process really runs even after
// a package manager repointed the symlink it was started through. It needs no cgo.
func processExecutable(pid int) (string, error) {
	buffer := make([]byte, procPIDPathMaxSize)
	if _, _, errno := syscall.Syscall6(syscall.SYS_PROC_INFO, procInfoCallPIDInfo, uintptr(pid), procPIDPathInfo, 0,
		uintptr(unsafe.Pointer(&buffer[0])), uintptr(len(buffer))); errno != 0 {
		return "", errno
	}
	// The raw syscall does not return the length through Go's r1; the path is NUL-terminated.
	path, _, _ := bytes.Cut(buffer, []byte{0})
	if len(path) == 0 {
		return "", errors.New("toolpath: process executable unavailable")
	}
	return string(path), nil
}
