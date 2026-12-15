package toolpath

import (
	"context"
	"errors"
	"path/filepath"
)

// ProcessExecutable returns the absolute path of the binary a running process was started
// from. It fails when the process is gone, the binary was replaced or removed, or the path
// is not an executable regular file.
func ProcessExecutable(pid int) (string, error) {
	if pid <= 0 {
		return "", errors.New("toolpath: invalid pid")
	}
	path, err := processExecutable(pid)
	if err != nil {
		return "", err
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
