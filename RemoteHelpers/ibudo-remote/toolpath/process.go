package toolpath

import (
	"context"
	"errors"
	"path/filepath"
	"runtime"
	"strings"

	"ibudo-remote/procinfo"
)

// ProcessExecutable returns the absolute path of the binary a running process executes. On
// macOS the kernel resolves symlinks, so the path names the running binary even if a symlink
// it was started through now points elsewhere; on Linux it is /proc/<pid>/exe. It fails when
// the process is gone, the binary was removed (Linux), or the path is not an executable
// regular file. Where the binary was replaced in place at the same path, the path alone cannot
// tell, so it names the new file.
func ProcessExecutable(pid int) (string, error) {
	if pid <= 0 {
		return "", errors.New("toolpath: invalid pid")
	}
	path, err := procinfo.Executable(pid)
	if err != nil {
		return "", err
	}
	// The kernel appends this once the binary was replaced or removed; the path then names
	// a file that is no longer what the process runs.
	if runtime.GOOS == "linux" && strings.HasSuffix(path, " (deleted)") {
		return "", errors.New("toolpath: process executable deleted")
	}
	if !filepath.IsAbs(path) || !executable(path) {
		return "", errors.New("toolpath: process executable unavailable")
	}
	return path, nil
}

// Tmux returns the binary that runs the tmux server serverPID, so clients always speak the
// server's own protocol version. Without a usable PID it resolves tmux on the login-shell PATH.
func Tmux(ctx context.Context, serverPID int) (string, error) {
	return Default.Tmux(ctx, serverPID)
}

func (r *Resolver) Tmux(ctx context.Context, serverPID int) (string, error) {
	if serverPID > 0 {
		// A dead server's PID can be reused by another program; never run that as tmux.
		if path, err := ProcessExecutable(serverPID); err == nil && filepath.Base(path) == "tmux" {
			return path, nil
		}
	}
	return r.Resolve(ctx, "tmux")
}
