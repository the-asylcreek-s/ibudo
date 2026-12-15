//go:build darwin

package toolpath

import (
	"bytes"
	"errors"
	"syscall"
	"unsafe"
)

// processExecutable reads the exec path from sysctl KERN_PROCARGS2, which holds an int32
// argc followed by the NUL-terminated path the process was executed from. It needs no cgo.
func processExecutable(pid int) (string, error) {
	mib := [3]int32{1 /* CTL_KERN */, 49 /* KERN_PROCARGS2 */, int32(pid)}
	var size uintptr
	if err := sysctl(&mib, nil, &size); err != nil {
		return "", err
	}
	buffer := make([]byte, size)
	if err := sysctl(&mib, &buffer[0], &size); err != nil {
		return "", err
	}
	buffer = buffer[:size]
	if len(buffer) <= 4 {
		return "", errors.New("toolpath: short process arguments")
	}
	path, _, found := bytes.Cut(buffer[4:], []byte{0}) // skip argc
	if !found || len(path) == 0 {
		return "", errors.New("toolpath: process executable unavailable")
	}
	return string(path), nil
}

func sysctl(mib *[3]int32, old *byte, size *uintptr) error {
	if _, _, errno := syscall.Syscall6(syscall.SYS___SYSCTL, uintptr(unsafe.Pointer(&mib[0])), 3,
		uintptr(unsafe.Pointer(old)), uintptr(unsafe.Pointer(size)), 0, 0); errno != 0 {
		return errno
	}
	return nil
}
