//go:build linux

package procinfo

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"strconv"
	"strings"
	"sync"
	"syscall"
)

var bootID = sync.OnceValue(func() string {
	data, _ := os.ReadFile("/proc/sys/kernel/random/boot_id")
	return strings.TrimSpace(string(data))
})

// Read parses /proc/<pid>/stat and /proc/<pid>/status.
func Read(pid int) (Info, error) {
	if pid <= 0 {
		return Info{}, fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	dir := "/proc/" + strconv.Itoa(pid)
	stat, err := readProc(dir + "/stat")
	if err != nil {
		return Info{}, err
	}
	// comm may contain spaces and parentheses; every later field follows the last ')'.
	end := strings.LastIndexByte(stat, ')')
	if end < 0 {
		return Info{}, fmt.Errorf("process %d: malformed stat", pid)
	}
	fields := strings.Fields(stat[end+1:]) // fields[0] is stat field 3
	if len(fields) < 20 {
		return Info{}, fmt.Errorf("process %d: malformed stat", pid)
	}
	ppid, e1 := strconv.Atoi(fields[1])
	pgrp, e2 := strconv.Atoi(fields[2])
	tty, e3 := strconv.Atoi(fields[4])
	tpgid, e4 := strconv.Atoi(fields[5])
	if err := errors.Join(e1, e2, e3, e4); err != nil {
		return Info{}, fmt.Errorf("process %d: malformed stat: %w", pid, err)
	}
	info := Info{
		PID:      pid,
		PPID:     ppid,
		PGID:     pgrp,
		Start:    bootID() + ":" + fields[19],
		Inactive: strings.Contains("TtZX", fields[0]),
	}
	if tty > 0 {
		info.TTY = uint64(tty)
		if tpgid > 0 {
			info.TPGID = tpgid
		}
	}
	status, err := readProc(dir + "/status")
	if err != nil {
		return Info{}, err
	}
	if info.UID, info.EUID, err = parseUIDs(status); err != nil {
		return Info{}, fmt.Errorf("process %d: %w", pid, err)
	}
	return info, nil
}

func readProc(path string) (string, error) {
	data, err := os.ReadFile(path)
	if errors.Is(err, syscall.ESRCH) { // exited mid-read
		return "", fmt.Errorf("%s: %w", path, fs.ErrNotExist)
	}
	return string(data), err
}

func parseUIDs(status string) (uid, euid int, err error) {
	for _, line := range strings.Split(status, "\n") {
		rest, ok := strings.CutPrefix(line, "Uid:")
		if !ok {
			continue
		}
		fields := strings.Fields(rest)
		if len(fields) < 2 {
			break
		}
		uid, e1 := strconv.Atoi(fields[0])
		euid, e2 := strconv.Atoi(fields[1])
		return uid, euid, errors.Join(e1, e2)
	}
	return 0, 0, errors.New("no Uid line in status")
}
