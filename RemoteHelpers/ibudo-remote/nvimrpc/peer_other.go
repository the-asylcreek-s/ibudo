//go:build !darwin && !linux

package nvimrpc

import (
	"errors"
	"net"
)

func peerPID(*net.UnixConn) (int, error) {
	return 0, errors.New("nvimrpc: peer pid unsupported on this platform")
}
