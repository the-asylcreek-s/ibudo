package remotegit

import (
	"encoding/binary"
	"os"
	"syscall"
	"unsafe"
)

func conflictMetadataSupported(file *os.File, info *syscall.Stat_t) bool {
	if info.Flags != 0 {
		return false
	}
	attrs := struct {
		Count                           uint16
		Reserved                        uint16
		Common, Volume, Dir, File, Fork uint32
	}{Count: 5, Common: 0x00400000}
	buffer := make([]byte, 4096)
	_, _, errno := syscall.Syscall6(syscall.SYS_FGETATTRLIST, file.Fd(), uintptr(unsafe.Pointer(&attrs)), uintptr(unsafe.Pointer(&buffer[0])), uintptr(len(buffer)), 0, 0)
	return errno == 0 && binary.LittleEndian.Uint32(buffer[8:12]) == 0

}
func conflictXattrCall(file *os.File, op, name string, data []byte) (int, error) {
	var ptr uintptr
	if len(data) > 0 {
		ptr = uintptr(unsafe.Pointer(&data[0]))
	}
	var n uintptr
	var err syscall.Errno
	if op == "list" {
		n, _, err = syscall.Syscall6(syscall.SYS_FLISTXATTR, file.Fd(), ptr, uintptr(len(data)), 0, 0, 0)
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
func conflictTimes(info *syscall.Stat_t) string { return timeSignature(info.Mtimespec, info.Ctimespec) }
