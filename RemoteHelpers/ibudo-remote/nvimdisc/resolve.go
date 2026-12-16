package nvimdisc

import (
	"fmt"
	"os"
	"os/user"
	"path/filepath"
	"strings"

	"ibudo-remote/foreground"
	"ibudo-remote/internal/remotetool"
	"ibudo-remote/procinfo"
)

const argsLimit = 256 << 10

// system is what resolution asks the kernel; tests replace it.
type system struct {
	euid     int
	read     func(pid int) (procinfo.Info, error)
	exe      func(pid int) (string, error)
	children func(pid int) ([]int, error)
	sockets  func(pid int) ([]string, error)
	args     func(pid, max int) (argv, env []string, err error)
	identify func(procinfo.Info) (foreground.Identity, error)
	glob     func(pattern string) ([]string, error)
	username func() string
}

func realSystem() system {
	return system{
		euid:     os.Geteuid(),
		read:     procinfo.Read,
		exe:      procinfo.Executable,
		children: procinfo.Children,
		sockets:  procinfo.SocketPaths,
		args:     procinfo.Args,
		identify: foreground.Identify,
		glob:     filepath.Glob,
		username: func() string {
			if u, err := user.Current(); err == nil {
				return u.Username
			}
			return os.Getenv("USER")
		},
	}
}

// target is the editor a pane runs: its terminal UI process and, in tmux, the pane it is in.
type target struct {
	tui    foreground.Process
	paneID string // "" when the editor is the foreground of the pane itself
}

func isNvim(exe string) bool { return filepath.Base(exe) == "nvim" }

func hasNvim(id foreground.Identity) bool {
	for _, m := range id.Members {
		if isNvim(m.Exe) {
			return true
		}
	}
	return false
}

// target picks the editor to follow. The pane's own foreground wins when it holds Neovim; the
// active pane of a tmux client is the other source.
func (sy system) target(direct foreground.Identity, pane *remotetool.TmuxPane) (target, bool) {
	if !direct.IsZero() && hasNvim(direct) {
		return sy.leader(direct, "")
	}
	if pane == nil || pane.PID <= 0 {
		return target{}, false
	}
	id, ok := sy.paneForeground(pane.PID)
	if !ok {
		return target{}, false
	}
	return sy.leader(id, pane.PaneID)
}

// paneForeground is the job in the foreground of the terminal the pane's process runs on.
func (sy system) paneForeground(panePID int) (foreground.Identity, bool) {
	pane, err := sy.read(panePID)
	if err != nil || pane.TPGID <= 0 {
		return foreground.Identity{}, false
	}
	leader, err := sy.read(pane.TPGID)
	if err != nil || leader.TTY != pane.TTY {
		return foreground.Identity{}, false
	}
	id, err := sy.identify(leader)
	return id, err == nil
}

// leader applies the privacy rule: Neovim must lead the foreground process group. Tools such as
// git commit, sudoedit or crontab -e run the editor inside their own group, so there the leader
// is the tool; a shell job gives each job its own group. Only an editor the user is typing into
// directly passes, and it must be this user's.
func (sy system) leader(id foreground.Identity, paneID string) (target, bool) {
	l := id.Leader
	if l.PID == 0 || l.PID != id.PGID || !isNvim(l.Exe) {
		return target{}, false
	}
	info, err := sy.read(l.PID)
	if err != nil || info.Start != l.Start || info.EUID != sy.euid {
		return target{}, false
	}
	return target{tui: l, paneID: paneID}, true
}

// server finds the Neovim process that listens for RPC, and its socket. Neovim 0.10 and later
// run the editor core as a terminal-less child of the TUI; 0.9 is one process.
func (sy system) server(tui int) (pid int, socket string, err error) {
	kids, err := sy.children(tui)
	if err != nil {
		return 0, "", err
	}
	var servers []int
	for _, kid := range kids {
		info, err := sy.read(kid)
		if err != nil || info.TTY != 0 || info.EUID != sy.euid {
			continue
		}
		if exe, err := sy.exe(kid); err == nil && isNvim(exe) {
			servers = append(servers, kid)
		}
	}
	switch len(servers) {
	case 0:
		pid = tui
	case 1:
		pid = servers[0]
	default:
		return 0, "", fmt.Errorf("%d server processes under %d", len(servers), tui)
	}
	socket, err = sy.socket(pid)
	return pid, socket, err
}

// socket names the one unix socket pid listens on. The kernel's table comes first; where it
// cannot be read or names none, the --listen argument or Neovim's default location may.
func (sy system) socket(pid int) (string, error) {
	paths, err := sy.sockets(pid)
	if err == nil && len(paths) > 1 {
		return "", fmt.Errorf("process %d listens on %d sockets", pid, len(paths))
	}
	if err == nil && len(paths) == 1 {
		return paths[0], nil
	}
	argv, env, err := sy.args(pid, argsLimit)
	if err != nil {
		return "", err
	}
	if path := listenArgument(argv); path != "" {
		return path, nil
	}
	tmp := "/tmp"
	for _, entry := range env {
		if value, ok := strings.CutPrefix(entry, "TMPDIR="); ok && filepath.IsAbs(value) {
			tmp = value
		}
	}
	matches, err := sy.glob(filepath.Join(tmp, "nvim."+sy.username(), "*", fmt.Sprintf("nvim.%d.0", pid)))
	if err != nil || len(matches) != 1 {
		return "", fmt.Errorf("no unique socket for process %d", pid)
	}
	return matches[0], nil
}

// listenArgument returns the absolute path given to --listen, or "".
func listenArgument(argv []string) string {
	for i := 1; i < len(argv); i++ {
		value, ok := strings.CutPrefix(argv[i], "--listen=")
		if !ok && argv[i] == "--listen" && i+1 < len(argv) {
			value, ok = argv[i+1], true
		}
		if ok && filepath.IsAbs(value) {
			return filepath.Clean(value)
		}
	}
	return ""
}
