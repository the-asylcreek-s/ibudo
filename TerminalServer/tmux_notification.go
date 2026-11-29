package main

import (
	"bufio"
	"context"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"ibudo-remote/hosttools"
)

type tmuxServerKey struct {
	socket string
	pid    int
}

func notificationTmuxKey(client hosttools.TmuxClient) tmuxServerKey {
	return tmuxServerKey{client.SocketPath, client.ServerPID}
}

type tmuxNotifications struct {
	mu      sync.Mutex
	servers map[tmuxServerKey]*tmuxNotificationServer
}

type tmuxNotificationServer struct {
	clients  map[*terminal][]hosttools.TmuxClient
	streams  map[string]*tmuxNotificationStream
	revision uint64
	cached   uint64
	routes   map[string]tmuxNotificationRoute
}

type tmuxNotificationStream struct {
	session string
	cancel  context.CancelFunc
	done    chan struct{}
	ready   bool // guarded by tmuxNotifications.mu
}

type tmuxNotificationRoute struct {
	stream *tmuxNotificationStream
	owner  *terminal
	shown  bool
	active bool
}

func (s *server) observeTerminalTmux(t *terminal) func([]hosttools.TmuxClient) {
	var previous []hosttools.TmuxClient
	return func(clients []hosttools.TmuxClient) {
		n := &s.tmuxNotifications
		n.mu.Lock()
		defer n.mu.Unlock()
		updated := make(map[tmuxServerKey][]hosttools.TmuxClient)
		for _, client := range previous {
			updated[notificationTmuxKey(client)] = nil
		}
		for _, client := range clients {
			key := notificationTmuxKey(client)
			updated[key] = append(updated[key], client)
		}
		previous = clients
		for key, registrations := range updated {
			group := n.servers[key]
			if group == nil {
				if len(registrations) == 0 {
					continue
				}
				if n.servers == nil {
					n.servers = make(map[tmuxServerKey]*tmuxNotificationServer)
				}
				group = &tmuxNotificationServer{
					clients: make(map[*terminal][]hosttools.TmuxClient),
					streams: make(map[string]*tmuxNotificationStream),
				}
				n.servers[key] = group
			}
			if !slices.Equal(group.clients[t], registrations) {
				group.revision++
			}
			if len(registrations) == 0 {
				delete(group.clients, t)
			} else {
				group.clients[t] = registrations
			}
			s.syncTmuxNotificationStreams(key, group)
			if len(group.clients) == 0 {
				delete(n.servers, key)
			}
		}
		n.refreshCoverage(t)
	}
}

// Requires the registry lock. A PTY may be registered on more than one server.
func (n *tmuxNotifications) refreshCoverage(t *terminal) {
	for _, group := range n.servers {
		for _, client := range group.clients[t] {
			if stream := group.streams[client.SessionID]; stream != nil && stream.ready {
				t.tmuxNotificationCovered.Store(true)
				return
			}
		}
	}
	t.tmuxNotificationCovered.Store(false)
}

// The registry lock is held during reconciliation. Processes are started and
// reaped in their own goroutines.
func (s *server) syncTmuxNotificationStreams(key tmuxServerKey, group *tmuxNotificationServer) {
	sessions := make(map[string]bool)
	for _, clients := range group.clients {
		for _, client := range clients {
			sessions[client.SessionID] = true
		}
	}
	for session, stream := range group.streams {
		if !sessions[session] {
			delete(group.streams, session)
			stream.cancel()
			group.revision++
		}
	}
	for session := range sessions {
		if group.streams[session] != nil {
			continue
		}
		ctx, cancel := context.WithCancel(context.Background())
		stream := &tmuxNotificationStream{session: session, cancel: cancel, done: make(chan struct{})}
		group.streams[session] = stream
		group.revision++
		go s.runTmuxNotificationStream(ctx, key, group, stream)
	}
}

func (s *server) runTmuxNotificationStream(ctx context.Context, key tmuxServerKey, group *tmuxNotificationServer, stream *tmuxNotificationStream) {
	n := &s.tmuxNotifications
	defer func() {
		stream.cancel()
		n.mu.Lock()
		defer n.mu.Unlock()
		if group.streams[stream.session] == stream {
			delete(group.streams, stream.session)
			group.revision++
			for terminal := range group.clients {
				n.refreshCoverage(terminal)
			}
		}
		close(stream.done)
	}()

	binary := findHostTool("tmux")
	if binary == "" {
		return
	}
	cmd := tmuxNotificationCommand(ctx, binary, key, "-C", "attach-session", "-t", stream.session, "-E", "-f", "ignore-size")
	input, err := cmd.StdinPipe()
	if err != nil {
		return
	}
	defer input.Close()
	output, err := cmd.StdoutPipe()
	if err != nil {
		return
	}
	defer output.Close()
	if err := cmd.Start(); err != nil {
		return
	}
	defer func() {
		stream.cancel()
		_ = cmd.Wait()
	}()

	parsers := make(map[string]*terminalNotificationParser)
	lines := bufio.NewScanner(output)
	lines.Buffer(make([]byte, 8192), 1<<20)
	inResponse := false
	for ctx.Err() == nil && lines.Scan() {
		kind, value, _ := strings.Cut(lines.Text(), " ")
		switch kind {
		case "%begin":
			inResponse = true
		case "%end", "%error":
			inResponse = false
		case "%exit":
			return
		case "%output":
			pane, escaped, ok := strings.Cut(value, " ")
			if inResponse || !ok {
				continue
			}
			route := n.route(ctx, binary, key, group, stream, pane)
			if route.stream != stream || route.owner == nil {
				delete(parsers, pane)
				continue
			}
			parser := parsers[pane]
			if parser == nil {
				parser = &terminalNotificationParser{passthrough: &terminalNotificationParser{}}
			}
			parser.consume(decodeTmuxOutput(escaped), func(title, body string) {
				s.recordTerminalNotification(route.owner, title, body, map[string]any{
					"tmux_pane_id": pane,
					"active":       route.active,
				})
			})
			if parser.mode == notificationGround {
				delete(parsers, pane)
			} else {
				parsers[pane] = parser
			}
		case "%session-changed":
			n.mu.Lock()
			group.revision++
			if group.streams[stream.session] == stream && !stream.ready {
				stream.ready = true
				for terminal := range group.clients {
					n.refreshCoverage(terminal)
				}
			}
			n.mu.Unlock()
		case "%layout-change", "%window-pane-changed", "%session-window-changed",
			"%client-session-changed", "%client-detached",
			"%sessions-changed", "%window-add", "%window-close",
			"%unlinked-window-add", "%unlinked-window-close":
			n.mu.Lock()
			group.revision++
			n.mu.Unlock()
		}
	}
}

func tmuxNotificationCommand(ctx context.Context, binary string, key tmuxServerKey, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, binary, append([]string{"-u", "-S", key.socket}, args...)...)
	cmd.Env = slices.DeleteFunc(cmd.Environ(), func(entry string) bool {
		return strings.HasPrefix(entry, "TMUX=") || strings.HasPrefix(entry, "TMUX_PANE=")
	})
	return cmd
}

func decodeTmuxOutput(escaped string) []byte {
	out := make([]byte, 0, len(escaped))
	for i := 0; i < len(escaped); i++ {
		if escaped[i] == '\\' && i+3 < len(escaped) {
			if value, err := strconv.ParseUint(escaped[i+1:i+4], 8, 8); err == nil {
				out = append(out, byte(value))
				i += 3
				continue
			}
		}
		out = append(out, escaped[i])
	}
	return out
}

// Keep the existing stream while its session contains the pane. Focus changes
// can change the owner terminal without changing the stream receiving output.
func (n *tmuxNotifications) route(ctx context.Context, binary string, key tmuxServerKey, group *tmuxNotificationServer, stream *tmuxNotificationStream, pane string) tmuxNotificationRoute {
	ctx, cancel := context.WithTimeout(ctx, time.Second)
	defer cancel()
	for ctx.Err() == nil {
		n.mu.Lock()
		if group.streams[stream.session] != stream {
			n.mu.Unlock()
			return tmuxNotificationRoute{}
		}
		if group.cached == group.revision {
			route := group.routes[pane]
			n.mu.Unlock()
			return route
		}
		revision := group.revision
		n.mu.Unlock()

		cmd := tmuxNotificationCommand(ctx, binary, key,
			"list-clients", "-F", "client\t#{pid}\t#{client_tty}\t#{client_control_mode}\t#{session_id}\t#{window_id}\t#{pane_id}",
			";", "list-panes", "-a", "-F", "pane\t#{session_id}\t#{window_id}\t#{pane_id}")
		rows, err := cmd.Output()
		if err != nil {
			return tmuxNotificationRoute{}
		}
		n.mu.Lock()
		if revision == group.revision {
			group.updateRoutes(key, string(rows))
			group.cached = revision
		}
		n.mu.Unlock()
	}
	return tmuxNotificationRoute{}
}

func (g *tmuxNotificationServer) updateRoutes(key tmuxServerKey, rows string) {
	type paneLocation struct{ session, window string }
	type clientLocation struct{ session, window, pane string }
	type registeredClient struct {
		owner *terminal
		clientLocation
	}
	panes := make(map[string][]paneLocation)
	clients := make(map[string]clientLocation)
	pid := strconv.Itoa(key.pid)
	for row := range strings.SplitSeq(rows, "\n") {
		fields := strings.Split(row, "\t")
		switch {
		case len(fields) == 7 && fields[0] == "client" && fields[1] == pid && fields[3] == "0":
			clients[fields[2]] = clientLocation{fields[4], fields[5], fields[6]}
		case len(fields) == 4 && fields[0] == "pane":
			panes[fields[3]] = append(panes[fields[3]], paneLocation{fields[1], fields[2]})
		}
	}
	owners := make(map[string][]registeredClient)
	for terminal, registrations := range g.clients {
		for _, registration := range registrations {
			if actual, ok := clients[registration.TTY]; ok {
				owners[actual.session] = append(owners[actual.session], registeredClient{terminal, actual})
			}
		}
	}
	routes := make(map[string]tmuxNotificationRoute, len(panes))
	for pane, locations := range panes {
		var route tmuxNotificationRoute
		previous := g.routes[pane].stream
		for _, location := range locations {
			candidate := g.streams[location.session]
			if candidate != nil && (route.stream == nil || candidate == previous ||
				(route.stream != previous && candidate.session < route.stream.session)) {
				route.stream = candidate
			}
			for _, actual := range owners[location.session] {
				shown := actual.window == location.window
				if route.owner == nil || (shown && !route.shown) ||
					(shown == route.shown && actual.owner.id < route.owner.id) {
					route.owner, route.shown, route.active = actual.owner, shown, shown && actual.pane == pane
				}
			}
		}
		routes[pane] = route
	}
	g.routes = routes
}
