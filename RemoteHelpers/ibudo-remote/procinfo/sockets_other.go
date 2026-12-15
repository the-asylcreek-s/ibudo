//go:build !darwin && !linux

package procinfo

import "errors"

// Children is unsupported on this platform.
func Children(pid int) ([]int, error) {
	return nil, errors.New("procinfo: unsupported platform")
}

// SocketPaths is unsupported on this platform.
func SocketPaths(pid int) ([]string, error) {
	return nil, errors.New("procinfo: unsupported platform")
}
