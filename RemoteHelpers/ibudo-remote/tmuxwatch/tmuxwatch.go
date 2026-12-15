// Package tmuxwatch keeps a snapshot of a tmux server's clients and panes current through one
// control-mode client per (server, session). It reports state only; it never reads pane output.
package tmuxwatch

import (
	"bufio"
	"context"
	"io"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"ibudo-remote/toolpath"
)

// ServerKey names one tmux server: its socket and its process.
type ServerKey struct {
	Socket string
	PID    int
}

// ClientRow is one tmux client as list-clients reports it. The pane fields are the client's
// current pane.
type ClientRow struct {
	PID                         int
	TTY                         string
	Control                     bool
	SessionID, WindowID, PaneID string
	CWD                         string
}

// PaneRow is one pane as list-panes -a reports it.
type PaneRow struct {
	SessionID, WindowID, PaneID string
	SessionName, WindowName     string
	WindowIndex, PaneIndex      int
	Title, CWD                  string
	PID                         int
	TTY                         string
	Active, WindowActive        bool
	Command                     string // pane_current_command: changes when a program starts or ends in the pane
}

// State is the server's clients and panes at one moment.
type State struct {
	Server  ServerKey
	Clients []ClientRow
	Panes   []PaneRow
}

// Events receive what the hub observes. Callbacks run on the hub's goroutines and must not block.
type Events struct {
	// State delivers a fresh snapshot for the watched session.
	State func(ServerKey, string, State)
	// Ready(true) comes once the first snapshot is about to arrive. Ready(false) comes when a
	// stream stops for any reason other than its last release; there is no retry, the next
	// resolve starts a new one.
	Ready func(ServerKey, string, bool)
}

const (
	// coalesce groups a burst of notifications into one list.
	coalesce = 30 * time.Millisecond

	subscribe = `refresh-client -B 'v:%*:#{pane_current_path}#{pane_title}#{pane_current_command}'` + "\n"
	// Tagged rows make each reply block identify itself.
	list = "list-clients -F 'c\t#{client_pid}\t#{client_tty}\t#{client_control_mode}\t#{session_id}\t#{window_id}\t#{pane_id}\t#{pane_current_path}'" +
		" ; list-panes -a -F 'p\t#{session_id}\t#{window_id}\t#{pane_id}\t#{session_name}\t#{window_name}\t#{window_index}\t#{pane_index}\t#{pane_title}\t#{pane_current_path}\t#{pane_pid}\t#{pane_tty}\t#{pane_active}\t#{window_active}\t#{pane_current_command}'\n"
)

var structural = map[string]bool{
	"%window-add": true, "%window-close": true, "%window-renamed": true, "%layout-change": true,
	"%session-renamed": true, "%session-window-changed": true, "%window-pane-changed": true,
	"%sessions-changed": true, "%client-session-changed": true, "%client-detached": true,
	"%subscription-changed": true,
}

type streamKey struct {
	server  ServerKey
	session string
}

// Hub owns the control clients. Watches of the same server and session share one.
type Hub struct {
	ev      Events
	mu      sync.Mutex
	streams map[streamKey]*stream
}

// NewHub returns a hub that reports to ev.
func NewHub(ev Events) *Hub { return &Hub{ev: ev, streams: map[streamKey]*stream{}} }

type stream struct {
	hub     *Hub
	key     ServerKey
	session string
	binary  string
	cancel  context.CancelFunc
	refs    int // guarded by hub.mu

	lists atomic.Int64 // chained lists sent, for tests

	mu       sync.Mutex // guards the fields below
	stdin    io.WriteCloser
	timer    *time.Timer
	stopped  bool
	released bool // stopped by its last release
	ready    bool
	pid      int
}

// Watch starts, or joins, the control client for session on key's server, run with binary.
// Release it when the state is no longer needed; the last release stops the client.
func (h *Hub) Watch(key ServerKey, session, binary string) (release func()) {
	k := streamKey{key, session}
	h.mu.Lock()
	st := h.streams[k]
	joined := st != nil
	if !joined {
		ctx, cancel := context.WithCancel(context.Background())
		st = &stream{hub: h, key: key, session: session, binary: binary, cancel: cancel}
		h.streams[k] = st
		go st.run(ctx)
	}
	st.refs++
	h.mu.Unlock()
	if joined {
		st.markDirty() // the joiner has not seen the current state
	}
	return sync.OnceFunc(func() {
		h.mu.Lock()
		st.refs--
		last := st.refs == 0
		if last && h.streams[k] == st {
			delete(h.streams, k)
		}
		h.mu.Unlock()
		if last {
			st.stop(true)
		}
	})
}

func (st *stream) run(ctx context.Context) {
	cmd := toolpath.TmuxCommand(ctx, st.binary, "-S", st.key.Socket, "-C", "attach-session", "-t", st.session, "-E", "-f", "ignore-size")
	stdin, err := cmd.StdinPipe()
	if err == nil {
		var stdout io.ReadCloser
		if stdout, err = cmd.StdoutPipe(); err == nil && cmd.Start() == nil {
			st.mu.Lock()
			st.stdin, st.pid = stdin, cmd.Process.Pid
			stopped := st.stopped
			st.mu.Unlock()
			if !stopped {
				st.send(subscribe)
				st.sendList()
				st.read(stdout)
			}
			st.stop(false)
			_ = cmd.Wait()
		}
	}
	st.stop(false)
	st.hub.mu.Lock()
	if st.hub.streams[streamKey{st.key, st.session}] == st {
		delete(st.hub.streams, streamKey{st.key, st.session})
	}
	st.hub.mu.Unlock()
	st.mu.Lock()
	released := st.released
	st.mu.Unlock()
	if !released && st.hub.ev.Ready != nil {
		st.hub.ev.Ready(st.key, st.session, false)
	}
}

// stop ends the control client: it is killed and run reaps it. Safe to repeat.
func (st *stream) stop(byRelease bool) {
	st.mu.Lock()
	defer st.mu.Unlock()
	if byRelease {
		st.released = true
	}
	if st.stopped {
		return
	}
	st.stopped = true
	if st.timer != nil {
		st.timer.Stop()
	}
	st.cancel()
	if st.stdin != nil {
		_ = st.stdin.Close()
	}
}

func (st *stream) send(command string) {
	st.mu.Lock()
	defer st.mu.Unlock()
	if !st.stopped && st.stdin != nil {
		_, _ = io.WriteString(st.stdin, command)
	}
}

func (st *stream) sendList() {
	st.lists.Add(1)
	st.send(list)
}

// markDirty schedules one list; notifications arriving before it fires share it.
func (st *stream) markDirty() {
	st.mu.Lock()
	defer st.mu.Unlock()
	if st.stopped || st.timer != nil {
		return
	}
	st.timer = time.AfterFunc(coalesce, func() {
		st.mu.Lock()
		st.timer = nil
		st.mu.Unlock()
		st.sendList()
	})
}

// read frames the control-mode stream. Only replies to our own commands (begin flag 1) are used.
func (st *stream) read(output io.Reader) {
	lines := bufio.NewScanner(output)
	lines.Buffer(make([]byte, 8192), 1<<20)
	var clients []ClientRow
	var panes []PaneRow
	haveClients, inBlock, mine, fresh := false, false, false, false
	for lines.Scan() {
		line := lines.Text()
		if inBlock {
			switch {
			case strings.HasPrefix(line, "%end "):
				inBlock = false
				if mine && haveClients && panes != nil {
					if !st.publish(State{Server: st.key, Clients: clients, Panes: panes}) {
						return
					}
					clients, panes, haveClients = nil, nil, false
				}
			case strings.HasPrefix(line, "%error "):
				inBlock = false
				clients, panes, haveClients = nil, nil, false
			case mine && strings.HasPrefix(line, "c\t"):
				if fresh {
					clients, haveClients, fresh = nil, true, false
				}
				if row, ok := parseClient(line); ok {
					clients = append(clients, row)
				}
			case mine && strings.HasPrefix(line, "p\t"):
				if fresh {
					panes, fresh = nil, false
				}
				if row, ok := parsePane(line); ok {
					panes = append(panes, row)
				}
			}
			continue
		}
		kind, value, _ := strings.Cut(line, " ")
		switch {
		case kind == "%begin":
			fields := strings.Fields(value)
			inBlock, mine, fresh = true, len(fields) == 3 && fields[2] == "1", true
		case kind == "%exit":
			return
		case structural[kind]:
			st.markDirty()
		}
	}
}

// publish reports state and says whether the stream should go on.
func (st *stream) publish(state State) bool {
	human := false
	for _, client := range state.Clients {
		human = human || !client.Control
	}
	if !human {
		return false
	}
	st.mu.Lock()
	first := !st.ready
	st.ready = true
	stopped := st.stopped
	st.mu.Unlock()
	if stopped {
		return false
	}
	if first && st.hub.ev.Ready != nil {
		st.hub.ev.Ready(st.key, st.session, true)
	}
	if st.hub.ev.State != nil {
		st.hub.ev.State(st.key, st.session, state)
	}
	return true
}

func parseClient(line string) (ClientRow, bool) {
	f := strings.Split(line, "\t")
	if len(f) != 8 {
		return ClientRow{}, false
	}
	pid, err := strconv.Atoi(f[1])
	if err != nil {
		return ClientRow{}, false
	}
	return ClientRow{PID: pid, TTY: f[2], Control: f[3] == "1", SessionID: f[4], WindowID: f[5], PaneID: f[6], CWD: f[7]}, true
}

func parsePane(line string) (PaneRow, bool) {
	f := strings.Split(line, "\t")
	if len(f) != 15 {
		return PaneRow{}, false
	}
	windowIndex, e1 := strconv.Atoi(f[6])
	paneIndex, e2 := strconv.Atoi(f[7])
	pid, e3 := strconv.Atoi(f[10])
	if e1 != nil || e2 != nil || e3 != nil {
		return PaneRow{}, false
	}
	return PaneRow{
		SessionID: f[1], WindowID: f[2], PaneID: f[3], SessionName: f[4], WindowName: f[5],
		WindowIndex: windowIndex, PaneIndex: paneIndex, Title: f[8], CWD: f[9], PID: pid, TTY: f[11],
		Active: f[12] == "1", WindowActive: f[13] == "1", Command: f[14],
	}, true
}
