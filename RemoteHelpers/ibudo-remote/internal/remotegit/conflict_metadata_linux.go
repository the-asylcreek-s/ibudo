package remotegit

import (
	"os"
	"syscall"
	"unsafe"
)

func conflictMetadataSupported(file *os.File, info *syscall.Stat_t) bool {
	// Extent storage is ordinary filesystem bookkeeping. Other inode flags may
	// carry semantics that atomic replacement would lose, such as append-only.
	var flags uint64
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, file.Fd(), 0x80086601, uintptr(unsafe.Pointer(&flags)))
	if errno == syscall.ENOTTY || errno == syscall.EOPNOTSUPP {
		return true
	}
	return errno == 0 && flags & ^uint64(0x80000) == 0
}
func conflictXattrCall(file *os.File, op, name string, data []byte) (int, error) {
	var ptr uintptr
	if len(data) > 0 {
		ptr = uintptr(unsafe.Pointer(&data[0]))
	}
	var n uintptr
	var err syscall.Errno
	if op == "list" {
		n, _, err = syscall.Syscall(syscall.SYS_FLISTXATTR, file.Fd(), ptr, uintptr(len(data)))
	} else {
		key := append([]byte(name), 0)
		call := uintptr(syscall.SYS_FGETXATTR)
		if op == "set" {
			call = syscall.SYS_FSETXATTR
		}
		n, _, err = syscall.Syscall6(call, file.Fd(), uintptr(unsafe.Pointer(&key[0])), ptr, uintptr(len(data)), 0, 0)
	}
	if err != 0 {
		return 0, err
	}
	return int(n), nil
}
func conflictTimes(info *syscall.Stat_t) string { return timeSignature(info.Mtim, info.Ctim) }
