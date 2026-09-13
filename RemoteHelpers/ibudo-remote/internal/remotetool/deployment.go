package remotetool

import (
	"os"
	"syscall"
)

func secureAsset(path string, directory bool, executable ...bool) bool {
	mode := os.FileMode(0600)
	if directory || len(executable) > 0 && executable[0] {
		mode = 0700
	}
	info, err := os.Lstat(path)
	if err != nil || info.Mode().Perm() != mode {
		return false
	}
	if directory && !info.IsDir() || !directory && !info.Mode().IsRegular() {
		return false
	}
	stat, ok := info.Sys().(*syscall.Stat_t)
	return ok && stat.Uid == uint32(os.Geteuid())
}
