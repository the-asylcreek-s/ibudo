//go:build linux

package toolpath

import (
	"errors"
	"os"
	"strconv"
	"strings"
)

func processExecutable(pid int) (string, error) {
	target, err := os.Readlink("/proc/" + strconv.Itoa(pid) + "/exe")
	if err != nil {
		return "", err
	}
	// The kernel appends this once the binary was replaced or removed; the path then names
	// a file that is no longer what the process runs.
	if strings.HasSuffix(target, " (deleted)") {
		return "", errors.New("toolpath: process executable deleted")
	}
	return target, nil
}
