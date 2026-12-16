//go:build linux

package procinfo

import (
	"fmt"
	"io/fs"
	"os"
	"strconv"
	"strings"
)

// Children lists the direct children of pid. It reads /proc/<pid>/task/*/children and scans
// /proc when the kernel lacks that file (CONFIG_PROC_CHILDREN).
func Children(pid int) ([]int, error) {
	if pid <= 0 || pid > 2147483647 {
		return nil, fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	tasks, err := os.ReadDir("/proc/" + strconv.Itoa(pid) + "/task")
	if err != nil {
		return nil, err
	}
	pids := []int{}
	for _, task := range tasks {
		data, err := os.ReadFile("/proc/" + strconv.Itoa(pid) + "/task/" + task.Name() + "/children")
		if err != nil {
			if os.IsNotExist(err) {
				return scanChildren(pid)
			}
			continue // the thread exited
		}
		for _, field := range strings.Fields(string(data)) {
			if child, err := strconv.Atoi(field); err == nil {
				pids = append(pids, child)
			}
		}
	}
	return pids, nil
}

func scanChildren(pid int) ([]int, error) {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return nil, err
	}
	pids := []int{}
	for _, entry := range entries {
		candidate, err := strconv.Atoi(entry.Name())
		if err != nil {
			continue
		}
		if info, err := Read(candidate); err == nil && info.PPID == pid {
			pids = append(pids, candidate)
		}
	}
	return pids, nil
}
