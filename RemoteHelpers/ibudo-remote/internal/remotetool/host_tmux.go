package remotetool

import (
	"sort"
	"strconv"
)

// HostTmuxClient is the local routing information kept out of wire snapshots.
type HostTmuxClient struct {
	SocketPath string
	ServerPID  int
	SessionID  string
	TTY        string
}

// ObserveHostTmuxClients publishes under the service lock so registration,
// expiry and shutdown reach the host in order. The callback must not block on tmux.
func (s *Service) ObserveHostTmuxClients(tty string, observe func([]HostTmuxClient)) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.configured {
		s.hostTmuxTTY, s.observeTmux = tty, observe
		s.expire()
		s.publishHostTmuxClients()
	}
}

func (s *Service) publishHostTmuxClients() {
	if s.observeTmux == nil {
		return
	}
	var clients []HostTmuxClient
	for _, e := range s.entries {
		if e.registration.Tmux == nil || e.clientID != s.hostTmuxTTY || !ownedSocket(e.socketPath) {
			continue
		}
		tmux := e.registration.Tmux
		pid, err := strconv.Atoi(tmux.ServerID)
		if err == nil && pid > 1 {
			clients = append(clients, HostTmuxClient{e.socketPath, pid, tmux.SessionID, e.clientID})
		}
	}
	sort.Slice(clients, func(i, j int) bool {
		a, b := clients[i], clients[j]
		if a.SocketPath != b.SocketPath {
			return a.SocketPath < b.SocketPath
		}
		if a.ServerPID != b.ServerPID {
			return a.ServerPID < b.ServerPID
		}
		return a.SessionID < b.SessionID
	})
	s.observeTmux(clients)
	if !s.configured {
		s.observeTmux = nil
	}
}
