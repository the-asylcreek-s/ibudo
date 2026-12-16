//go:build darwin

package procinfo

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"io/fs"
)

const kernProcArgs2 = 49 // KERN_PROCARGS2

// Args reads the process's argv and initial environment with sysctl KERN_PROCARGS2. The area is
// read whole or not at all: more than maxBytes gives ErrArgsTooLarge.
func Args(pid, maxBytes int) (argv, env []string, err error) {
	if pid <= 0 || pid > 2147483647 || maxBytes <= 0 {
		return nil, nil, fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	mib := [3]int32{ctlKern, kernProcArgs2, int32(pid)}
	var size uintptr
	if err := sysctl(mib[:], nil, &size); err != nil {
		return nil, nil, fmt.Errorf("process %d: %w", pid, err)
	}
	// The kernel copies nothing into a buffer that is too small, so a larger area is refused.
	if size < 4 || size > uintptr(maxBytes) {
		return nil, nil, fmt.Errorf("process %d: %w", pid, ErrArgsTooLarge)
	}
	buffer := make([]byte, size)
	if err := sysctl(mib[:], &buffer[0], &size); err != nil {
		return nil, nil, fmt.Errorf("process %d: %w", pid, err)
	}
	return parseProcArgs2(buffer[:size])
}

// parseProcArgs2 splits the KERN_PROCARGS2 layout: int32 argc, the executable path, NUL padding,
// argc argument strings, then the environment up to the first empty string. Every string ends in
// NUL, so one without it was cut off and is dropped.
func parseProcArgs2(data []byte) (argv, env []string, err error) {
	if len(data) < 4 {
		return nil, nil, fmt.Errorf("malformed process arguments")
	}
	argc := int(int32(binary.NativeEndian.Uint32(data)))
	rest := data[4:]
	if argc < 0 {
		return nil, nil, fmt.Errorf("malformed process arguments")
	}
	_, rest, _ = bytes.Cut(rest, []byte{0}) // executable path
	rest = bytes.TrimLeft(rest, "\x00")
	next := func() (string, bool) {
		value, after, found := bytes.Cut(rest, []byte{0})
		if !found {
			return "", false
		}
		rest = after
		return string(value), true
	}
	for len(argv) < argc {
		value, ok := next()
		if !ok {
			return argv, nil, nil
		}
		argv = append(argv, value)
	}
	for {
		value, ok := next()
		if !ok || value == "" {
			return argv, env, nil
		}
		env = append(env, value)
	}
}
