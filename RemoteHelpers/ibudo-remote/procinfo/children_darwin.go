//go:build darwin

package procinfo

import (
	"errors"
	"fmt"
	"io/fs"
	"syscall"
	"unsafe"
)

const (
	procInfoCallListPIDs = 1 // PROC_INFO_CALL_LISTPIDS
	procPPIDOnly         = 6 // PROC_PPID_ONLY
)

// procInfo calls proc_info(2). A nil buffer asks for the size the result needs.
func procInfo(call, pid, flavor int, arg uint64, buffer []byte) (int, error) {
	var ptr unsafe.Pointer
	if len(buffer) > 0 {
		ptr = unsafe.Pointer(&buffer[0])
	}
	n, _, errno := syscall.Syscall6(syscall.SYS_PROC_INFO, uintptr(call), uintptr(pid), uintptr(flavor),
		uintptr(arg), uintptr(ptr), uintptr(len(buffer)))
	if errno != 0 {
		if errno == syscall.ESRCH {
			return 0, fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
		}
		return 0, errno
	}
	return int(n), nil
}

// Children lists the direct children of pid with proc_info LISTPIDS.
func Children(pid int) ([]int, error) {
	if pid <= 0 || pid > 2147483647 {
		return nil, fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	for attempt := 0; attempt < 3; attempt++ {
		size, err := procInfo(procInfoCallListPIDs, procPPIDOnly, pid, 0, nil)
		if err != nil {
			return nil, err
		}
		buffer := make([]byte, size+16*4) // room for children forked since the size query
		n, err := procInfo(procInfoCallListPIDs, procPPIDOnly, pid, 0, buffer)
		if err != nil {
			return nil, err
		}
		if n >= len(buffer) {
			continue // filled completely; some may be cut off
		}
		pids := make([]int, 0, n/4)
		for offset := 0; offset+4 <= n; offset += 4 {
			if child := *(*int32)(unsafe.Pointer(&buffer[offset])); child > 0 {
				pids = append(pids, int(child))
			}
		}
		return pids, nil
	}
	return nil, errors.New("children changed while reading")
}
