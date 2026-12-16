//go:build !darwin && !linux

package procinfo

import "errors"

// Read is unsupported on this platform.
func Read(pid int) (Info, error) {
	return Info{}, errors.New("procinfo: unsupported platform")
}

// GroupMembers is unsupported on this platform.
func GroupMembers(pgid int) ([]Info, error) {
	return nil, errors.New("procinfo: unsupported platform")
}

// Cwd is unsupported on this platform.
func Cwd(pid int) (string, error) {
	return "", errors.New("procinfo: unsupported platform")
}

// Executable is unsupported on this platform.
func Executable(pid int) (string, error) {
	return "", errors.New("procinfo: unsupported platform")
}
