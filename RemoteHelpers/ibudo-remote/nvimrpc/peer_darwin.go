//go:build darwin

package nvimrpc

import (
	"net"
	"syscall"
	"unsafe"
)

const (
	solLocal     = 0 // SOL_LOCAL
	localPeerPID = 2 // LOCAL_PEERPID
)

// peerPID returns the pid of the process listening on the other end of conn.
func peerPID(conn *net.UnixConn) (int, error) {
	raw, err := conn.SyscallConn()
	if err != nil {
		return 0, err
	}
	var pid int32
	var errno syscall.Errno
	if err := raw.Control(func(fd uintptr) {
		size := uint32(unsafe.Sizeof(pid))
		_, _, errno = syscall.Syscall6(syscall.SYS_GETSOCKOPT, fd, solLocal, localPeerPID,
			uintptr(unsafe.Pointer(&pid)), uintptr(unsafe.Pointer(&size)), 0)
	}); err != nil {
		return 0, err
	}
	if errno != 0 {
		return 0, errno
	}
	return int(pid), nil
}
