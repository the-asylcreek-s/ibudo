//go:build !darwin && !linux

package procinfo

import "errors"

// Args is unsupported on this platform.
func Args(pid, maxBytes int) (argv, env []string, err error) {
	return nil, nil, errors.ErrUnsupported
}
