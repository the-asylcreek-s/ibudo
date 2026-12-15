//go:build linux

package procinfo

import (
	"fmt"
	"io/fs"
	"os"
	"strconv"
	"strings"
)

// SocketPaths lists the filesystem paths of the unix sockets pid is listening on.
func SocketPaths(pid int) ([]string, error) {
	if pid <= 0 || pid > 2147483647 {
		return nil, fmt.Errorf("process %d: %w", pid, fs.ErrNotExist)
	}
	dir := "/proc/" + strconv.Itoa(pid) + "/fd"
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, err
	}
	inodes := map[string]bool{}
	for _, entry := range entries {
		target, err := os.Readlink(dir + "/" + entry.Name())
		if inode, ok := strings.CutPrefix(target, "socket:["); err == nil && ok {
			inodes[strings.TrimSuffix(inode, "]")] = true
		}
	}
	table, err := os.ReadFile("/proc/net/unix")
	if err != nil {
		return nil, err
	}
	return listeningUnixPaths(string(table), inodes), nil
}
