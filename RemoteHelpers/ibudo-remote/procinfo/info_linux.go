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
		Start:    bootID() + ":" + padStart(fields[19]),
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

// padStart zero-pads the jiffies counter so Start values order lexically within one boot.
func padStart(ticks string) string {
	if len(ticks) >= 20 {
		return ticks
	}
	return strings.Repeat("0", 20-len(ticks)) + ticks
}

// GroupMembers scans /proc for the processes in process group pgid.
func GroupMembers(pgid int) ([]Info, error) {
	if pgid <= 0 {
		return nil, fmt.Errorf("process group %d: %w", pgid, fs.ErrNotExist)
	}
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return nil, err
	}
	var members []Info
	for _, entry := range entries {
		pid, err := strconv.Atoi(entry.Name())
		if err != nil {
			continue
		}
		if info, err := Read(pid); err == nil && info.PGID == pgid {
			members = append(members, info)
		}
	}
	return members, nil
}

// Executable reads the /proc/<pid>/exe link. The kernel appends " (deleted)" once the binary
// was replaced or removed; callers decide what to do with that.
func Executable(pid int) (string, error) {
	if pid <= 0 {
		return "", fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	path, err := os.Readlink("/proc/" + strconv.Itoa(pid) + "/exe")
	// A binary replaced since the process started, as a package upgrade does, reads
	// "<path> (deleted)"; the path names the same program, now its upgraded copy.
	return strings.TrimSuffix(path, " (deleted)"), err
}

// Cwd reads the /proc/<pid>/cwd link.
func Cwd(pid int) (string, error) {
	if pid <= 0 {
		return "", fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	link, err := os.Readlink("/proc/" + strconv.Itoa(pid) + "/cwd")
	if err != nil {
		return "", err
	}
	return parseCwdLink(link)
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
