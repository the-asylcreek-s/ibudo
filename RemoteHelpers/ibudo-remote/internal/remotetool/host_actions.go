package remotetool

import (
	"errors"
	"os"
	"strconv"
	"strings"
	"syscall"

	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/procinfo"
)

type HostPTY struct {
	TTY       string
	RouteRoot string
	Dual      bool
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
	if !e.owned && !s.now().Before(e.expires) {
		return staleToolIdentity
	}
	return executeAction(e, r)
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
	if e.owned { // the helper found it in this pane's own service; no plugin route to check
		return s.ownedNvimOn(e, foregroundPID, pty.TTY)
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

// ownedNvimOn says whether the helper-discovered Neovim e, whose foreground process is
// foregroundPID, runs on the terminal tty: directly, or in the pane the owned tmux client on tty
// shows. An empty tty accepts any client. It asks the kernel only. Requires s.mu.
func (s *Service) ownedNvimOn(e *entry, foregroundPID int, tty string) bool {
	if e.registration.TmuxPaneID == "" {
		return tty == "" || processHasTTY(foregroundPID, tty)
	}
	for _, owner := range s.entries {
		if owner.owned && owner.registration.Address.ToolKind == "tmux" && owner.registration.Tmux != nil &&
			owner.registration.Tmux.PaneID == e.registration.TmuxPaneID && (tty == "" || owner.clientID == tty) && owner.anchor.panePID > 0 {
			return processHasTTY(foregroundPID, owner.anchor.paneTTY) && processDescendsFrom(foregroundPID, owner.anchor.panePID)
		}
	}
	return false
}

func processHasTTY(pid int, tty string) bool {
	stat, err := os.Stat(tty)
	if err != nil {
		return false
	}
	device, ok := stat.Sys().(*syscall.Stat_t)
	info, err := procinfo.Read(pid)
	// Terminal device numbers fit in 32 bits; Darwin's Rdev is a signed int32.
	return ok && err == nil && info.TTY == uint64(uint32(device.Rdev)) && info.Foreground() && !info.Inactive
}
