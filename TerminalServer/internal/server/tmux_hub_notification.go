package server

import (
	"sync"

	"ibudo-remote/hosttools"
	"ibudo-remote/tmuxwatch"
)

// tmuxNotifications routes what the shared tmux hub sees to the terminals this server owns.
// The hub watches a session once some pane's discoverer found a client of it; this server only
// reads the hub's events and maps a tmux client to the terminal whose PTY it runs on.
type tmuxNotifications struct {
	once sync.Once

	// mu is taken by hub callbacks, which can run while a terminal is closing under s.mu, so
	// nothing here may take s.mu.
	mu        sync.Mutex
	terminals map[*terminal]struct{}         // terminals whose PTY a tmux client could run on
	streams   map[tmuxStream]tmuxwatch.State // watched sessions and their latest state
}

type tmuxStream struct {
	server  tmuxwatch.ServerKey
	session string
}

// observeTmux starts reading the hub's events, once.
func (s *server) observeTmux() {
	s.tmuxNotifications.once.Do(func() {
		hosttools.ObserveTmux(hosttools.TmuxObserver{
			State: s.tmuxState, Notification: s.tmuxNotification, CommandFinished: s.tmuxCommandFinished, Stopped: s.tmuxStopped,
		})
	})
}

// addTmuxTerminal makes t a candidate owner of what tmux clients on its PTY report.
func (s *server) addTmuxTerminal(t *terminal) {
	n := &s.tmuxNotifications
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.terminals == nil {
		n.terminals = make(map[*terminal]struct{})
	}
	n.terminals[t] = struct{}{}
	t.tmuxRoutes = n
}

// forgetTmux drops t from the candidates when it closes.
func (t *terminal) forgetTmux() {
	if n := t.tmuxRoutes; n != nil {
		n.mu.Lock()
		delete(n.terminals, t)
		n.mu.Unlock()
	}
}

func (s *server) tmuxState(server tmuxwatch.ServerKey, session string, state tmuxwatch.State) {
	n := &s.tmuxNotifications
	n.mu.Lock()
	defer n.mu.Unlock()
	if n.streams == nil {
		n.streams = make(map[tmuxStream]tmuxwatch.State)
	}
	n.streams[tmuxStream{server, session}] = state
	n.refreshCoverage()
}

func (s *server) tmuxStopped(server tmuxwatch.ServerKey, session string) {
	n := &s.tmuxNotifications
	n.mu.Lock()
	defer n.mu.Unlock()
	delete(n.streams, tmuxStream{server, session})
	n.refreshCoverage()
}

// refreshCoverage marks a terminal covered while a live stream watches the session its tmux
// client is in: that stream reports what the client shows, so the PTY's own OSC parsing stands down.
// Requires n.mu.
func (n *tmuxNotifications) refreshCoverage() {
	for t := range n.terminals {
		covered := false
		for stream, state := range n.streams {
			for _, c := range state.Clients {
				covered = covered || (!c.Control && c.TTY == t.toolTTY && c.SessionID == stream.session)
			}
		}
		t.tmuxNotificationCovered.Store(covered)
	}
}

type tmuxNotificationRoute struct {
	owner         *terminal
	shown, active bool
}

func (s *server) tmuxNotification(server tmuxwatch.ServerKey, session, pane, title, body string, state tmuxwatch.State) {
	n := &s.tmuxNotifications
	n.mu.Lock()
	route := n.route(server, session, pane, state)
	n.mu.Unlock()
	if route.owner != nil {
		s.recordTerminalNotification(route.owner, title, body, map[string]any{
			"tmux_pane_id": pane,
			"active":       route.active,
		})
	}
}

// tmuxCommandFinished counts a finished command for the terminal that owns the pane, by the same
// route as a notification.
func (s *server) tmuxCommandFinished(server tmuxwatch.ServerKey, session, pane string, state tmuxwatch.State) {
	n := &s.tmuxNotifications
	n.mu.Lock()
	route := n.route(server, session, pane, state)
	n.mu.Unlock()
	// The counter lives under s.mu, which a hub callback must not take (see tmuxNotifications), so
	// marks are counted here and one goroutine adds a burst of them at once.
	if route.owner != nil && route.owner.commandsFinishedPending.Add(1) == 1 {
		go s.recordCommandsFinished(route.owner)
	}
}

// route says which terminal a notification from pane, read on session's stream, belongs to; the
// zero route drops it. A pane linked into several sessions reaches every watching stream, so
// only the lowest watched session's stream passes it on. The owner is the terminal whose client
// shows the pane's window, else the lowest terminal id. Requires n.mu.
func (n *tmuxNotifications) route(server tmuxwatch.ServerKey, session, pane string, state tmuxwatch.State) tmuxNotificationRoute {
	var locations []tmuxwatch.PaneRow
	for _, p := range state.Panes {
		if p.PaneID == pane {
			locations = append(locations, p)
		}
	}
	elected := ""
	for _, location := range locations {
		if _, live := n.streams[tmuxStream{server, location.SessionID}]; live && (elected == "" || location.SessionID < elected) {
			elected = location.SessionID
		}
	}
	if elected == "" || elected != session {
		return tmuxNotificationRoute{}
	}
	byTTY := make(map[string]*terminal, len(n.terminals))
	for t := range n.terminals {
		byTTY[t.toolTTY] = t
	}
	var route tmuxNotificationRoute
	for _, location := range locations {
		for _, c := range state.Clients {
			t := byTTY[c.TTY]
			if c.Control || t == nil || c.SessionID != location.SessionID {
				continue
			}
			shown := c.WindowID == location.WindowID
			if route.owner == nil || (shown && !route.shown) || (shown == route.shown && t.id < route.owner.id) {
				route = tmuxNotificationRoute{owner: t, shown: shown, active: shown && c.PaneID == pane}
			}
		}
	}
	return route
}
