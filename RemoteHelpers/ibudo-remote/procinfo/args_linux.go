//go:build linux

package procinfo

import (
	"bytes"
	"fmt"
	"io"
	"io/fs"
	"os"
	"strconv"
)

// Args reads /proc/<pid>/cmdline and /proc/<pid>/environ. The two are read whole or not at all:
// more than maxBytes together gives ErrArgsTooLarge.
func Args(pid, maxBytes int) (argv, env []string, err error) {
	if pid <= 0 || maxBytes <= 0 {
		return nil, nil, fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	dir := "/proc/" + strconv.Itoa(pid)
	cmdline, err := readLimited(dir+"/cmdline", maxBytes)
	if err != nil {
		return nil, nil, fmt.Errorf("process %d: %w", pid, err)
	}
	environ, err := readLimited(dir+"/environ", maxBytes-len(cmdline))
	if err != nil {
		return nil, nil, fmt.Errorf("process %d: %w", pid, err)
	}
	return splitNUL(cmdline), splitNUL(environ), nil
}

func readLimited(path string, limit int) ([]byte, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, int64(limit)+1))
	if err != nil {
		return nil, err
	}
	if len(data) > limit {
		return nil, ErrArgsTooLarge
	}
	return data, nil
}

func splitNUL(data []byte) []string {
	var out []string
	for len(data) > 0 {
		value, rest, _ := bytes.Cut(data, []byte{0})
		out = append(out, string(value))
		data = rest
	}
	return out
}
