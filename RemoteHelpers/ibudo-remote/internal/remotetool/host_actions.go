package remotetool

import (
	"errors"
	"os"
	"syscall"

	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/procinfo"
)

type HostPTY struct {
	TTY       string
	RouteRoot string
}

var staleToolIdentity = errors.New("stale_tool_identity")

// HostAction runs a tool action for the terminal on pty. Under s.mu it finds the one r names
// and copies what the checks need; the tmux, kernel and Neovim I/O runs with the lock released,
// so a slow tool cannot stall the service. If the entry was replaced or removed meanwhile, the
// result is stale_tool_identity, as in Action.
func (s *Service) HostAction(r Request, pty HostPTY) error {
	s.mu.Lock()
	e := s.actionEntry(r)
	if e == nil || pty.TTY == "" {
		s.mu.Unlock()
		return staleToolIdentity
	}
	verify, err := s.hostVerifier(e, r, pty)
	copy := *e
	seam := s.hostActionForTesting
	s.mu.Unlock()
	if err != nil {
		return err
	}
	if seam != nil {
		err = seam(copy, r)
	} else {
		if verify != nil && !verify() {
			return staleToolIdentity
		}
		err = executeAction(&copy, r)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.entries[r.RegistrationID] != e {
		return staleToolIdentity
	}
	return err
}

// hostVerifier validates r against e and returns the check that must pass before the action
// runs, or nil when nothing is left to check. The check reads only copies, so it can run without
// s.mu. Requires s.mu.
func (s *Service) hostVerifier(e *entry, r Request, pty HostPTY) (func() bool, error) {
	channel := s.channel
	if r.Method == "tool.tmux.select" && e.registration.Tmux != nil {
		client := *e
		return func() bool { return hostTmuxClient(&client, channel, pty) }, nil
	}
	if r.Method != "tool.nvim.open" || e.registration.Address.ToolKind != "nvim" {
		return nil, errors.New("invalid_tool_action")
	}
	foregroundPID := foregroundProcessPID(e.processID, e.foregroundProcessID)
	if foregroundPID == 0 {
		return nil, staleToolIdentity
	}
	if !s.nvimOn(e, foregroundPID, pty.TTY) {
		return nil, staleToolIdentity
	}
	return nil, nil
}

func hostTmuxClient(e *entry, channel remotecwd.Channel, pty HostPTY) bool {
	if e.clientID != pty.TTY || !ownedSocket(e.socketPath) {
		return false
	}
	pid, err := tmuxClientPID(e.socketPath, e.clientID)
	if err != nil || !hostRouteOwns(channel, pty, pid) {
		return false
	}
	rows, err := tmuxOutput("-S", e.socketPath, "list-clients", "-F", tmuxClientFormat)
	if err != nil {
		return false
	}
	fields, err := owningTmuxClientFields(rows, e.clientID)
	return err == nil && fields[0] == e.registration.Tmux.ServerID
}

func hostRouteOwns(channel remotecwd.Channel, pty HostPTY, pid int) bool {
	route, err := readTTYRouteInRoot(pty.RouteRoot, pty.TTY, pid)
	if err != nil {
		return false
	}
	routed, err := remotecwd.ParseChannel(route.Channel)
	return err == nil && routed == channel
}

// nvimOn says whether the discovered Neovim e, whose foreground process is foregroundPID, runs
// on the terminal tty: directly, or in the pane the discovered tmux client on tty shows. An empty tty accepts any client. It asks the kernel only. Requires s.mu.
func (s *Service) nvimOn(e *entry, foregroundPID int, tty string) bool {
	if e.registration.TmuxPaneID == "" {
		return tty == "" || processHasTTY(foregroundPID, tty)
	}
	for _, owner := range s.entries {
		if owner.registration.Address.ToolKind == "tmux" && owner.registration.Tmux != nil &&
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
