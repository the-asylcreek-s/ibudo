package remotetool

import (
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"ibudo-remote/internal/remotecwd"
)

type HostPTY struct {
	TTY       string
	RouteRoot string
	Dual      bool
	Workspace string
}

var staleToolIdentity = errors.New("stale_tool_identity")

// HostAction keeps expiry and PTY teardown serialized with the checked action.
func (s *Service) HostAction(r Request, pty HostPTY) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expire()
	e := s.actionEntry(r)
	if e == nil || pty.TTY == "" {
		return staleToolIdentity
	}
	if r.Method == "tool.tmux.select" && e.registration.Tmux != nil {
		if !s.hostTmuxClient(e, pty) {
			return staleToolIdentity
		}
	} else if r.Method == "tool.nvim.open" && e.registration.Address.ToolKind == "nvim" {
		if !s.hostNvim(e, pty) {
			return staleToolIdentity
		}
	} else {
		return errors.New("invalid_tool_action")
	}
	if !s.now().Before(e.expires) {
		return staleToolIdentity
	}
	return executeAction(e, r, pty.Workspace)
}

func (s *Service) hostTmuxClient(e *entry, pty HostPTY) bool {
	if e.clientID != pty.TTY || !ownedSocket(e.socketPath) {
		return false
	}
	pid, err := tmuxClientPID(e.socketPath, e.clientID)
	if err != nil || !s.hostRouteOwns(pty, pid) {
		return false
	}
	rows, err := tmuxOutput("-S", e.socketPath, "list-clients", "-F", tmuxClientFormat)
	if err != nil {
		return false
	}
	fields, err := owningTmuxClientFields(rows, e.clientID)
	return err == nil && fields[0] == e.registration.Tmux.ServerID
}

func (s *Service) hostRouteOwns(pty HostPTY, pid int) bool {
	route, err := readTTYRouteInRoot(pty.RouteRoot, pty.TTY, pid, pty.Dual)
	if err != nil {
		return false
	}
	channel, err := remotecwd.ParseChannel(route.Channel)
	return err == nil && s.channel == channel
}

func (s *Service) hostNvim(e *entry, pty HostPTY) bool {
	foregroundPID := foregroundProcessPID(e.processID, e.foregroundProcessID)
	if foregroundPID == 0 {
		return false
	}
	if e.registration.TmuxPaneID == "" {
		return processHasTTY(foregroundPID, pty.TTY) && s.hostRouteOwns(pty, foregroundPID)
	}
	var owner *entry
	for _, candidate := range s.entries {
		if candidate.registration.Tmux != nil && candidate.registration.Tmux.PaneID == e.registration.TmuxPaneID {
			if owner != nil {
				return false
			}
			owner = candidate
		}
	}
	if owner == nil || !s.hostTmuxClient(owner, pty) {
		return false
	}
	rows, err := tmuxOutput("-S", owner.socketPath, "list-clients", "-F", tmuxClientFormat)
	if err != nil {
		return false
	}
	fields, err := owningTmuxClientFields(rows, owner.clientID)
	if err != nil || fields[3] != e.registration.TmuxPaneID {
		return false
	}
	pane, err := tmuxOutput("-S", owner.socketPath, "display-message", "-p", "-t", fields[3], "#{pane_pid}\t#{pane_tty}")
	parts := strings.Split(pane, "\t")
	if err != nil || len(parts) != 2 {
		return false
	}
	pid, err := strconv.Atoi(parts[0])
	return err == nil && processHasTTY(foregroundPID, parts[1]) && processDescendsFrom(foregroundPID, pid)
}

func processHasTTY(pid int, tty string) bool {
	result, err := commandOutput("/bin/ps", "-p", strconv.Itoa(pid), "-o", "tty=,stat=")
	fields := strings.Fields(result)
	return err == nil && len(fields) == 2 && filepath.Join("/dev", fields[0]) == tty &&
		strings.Contains(fields[1], "+") && !strings.ContainsAny(fields[1], "TZ")
}

func rootedFile(root, path string) (string, bool) {
	if root == "" {
		return "", false
	}
	target, err := filepath.EvalSymlinks(path)
	if err != nil {
		return "", false
	}
	relative, err := filepath.Rel(root, target)
	if err != nil || relative == "." || relative == ".." || strings.HasPrefix(relative, ".."+string(filepath.Separator)) {
		return "", false
	}
	info, err := os.Stat(target)
	return target, err == nil && info.Mode().IsRegular()
}
