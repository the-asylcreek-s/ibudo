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
}

var staleToolIdentity = errors.New("stale_tool_identity")

// HostAction runs a tool action for the terminal on pty. Under s.mu it expires entries, finds
// the one r names and copies what the checks need; the tmux, kernel and Neovim I/O runs with the
// lock released, so a slow tool cannot stall the service. If the entry was replaced, removed or
// expired meanwhile, the result is stale_tool_identity, as in Action.
func (s *Service) HostAction(r Request, pty HostPTY) error {
	s.mu.Lock()
	s.expire()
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
	if s.entries[r.RegistrationID] != e || !e.owned && !s.now().Before(e.expires) {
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
	if e.owned { // the helper found it in this pane's own service; no plugin route to check
		if !s.ownedNvimOn(e, foregroundPID, pty.TTY) {
			return nil, staleToolIdentity
		}
		return nil, nil
	}
	paneID := e.registration.TmuxPaneID
	if paneID == "" {
		return func() bool {
			return processHasTTY(foregroundPID, pty.TTY) && hostRouteOwns(channel, pty, foregroundPID)
		}, nil
	}
	var owner *entry
	for _, candidate := range s.entries {
		if candidate.registration.Tmux != nil && candidate.registration.Tmux.PaneID == paneID {
			if owner != nil {
				return nil, staleToolIdentity
			}
			owner = candidate
		}
	}
	if owner == nil {
		return nil, staleToolIdentity
	}
	ownerCopy := *owner
	return func() bool { return hostNvimInTmuxPane(&ownerCopy, paneID, foregroundPID, channel, pty) }, nil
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

// hostNvimInTmuxPane says whether the Neovim running as foregroundPID lives in pane paneID of
// the tmux client the plugin entry owner describes, and that client is the one on pty.
func hostNvimInTmuxPane(owner *entry, paneID string, foregroundPID int, channel remotecwd.Channel, pty HostPTY) bool {
	if !hostTmuxClient(owner, channel, pty) {
		return false
	}
	rows, err := tmuxOutput("-S", owner.socketPath, "list-clients", "-F", tmuxClientFormat)
	if err != nil {
		return false
	}
	fields, err := owningTmuxClientFields(rows, owner.clientID)
	if err != nil || fields[3] != paneID {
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
