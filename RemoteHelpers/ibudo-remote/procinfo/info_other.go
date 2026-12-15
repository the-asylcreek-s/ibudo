//go:build !darwin && !linux

package procinfo

import "errors"

// Read is unsupported on this platform.
func Read(pid int) (Info, error) {
	return Info{}, errors.New("procinfo: unsupported platform")
}
