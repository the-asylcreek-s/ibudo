package remotetool

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"ibudo-remote/foreground"
	"ibudo-remote/nvimrpc"
	"ibudo-remote/procinfo"
	"ibudo-remote/tmuxwatch"
	"ibudo-remote/toolpath"
)

const (
	tmuxArgsLimit    = 256 << 10
	tmuxQueryTimeout = 2 * time.Second
)

// tmuxRoute is what a tmuxwatch event names; the bindings watching it receive the event.
type tmuxRoute struct {
	key     tmuxwatch.ServerKey
	session string
}

// tmuxRouter hands the hub's events to the discoverers whose bindings watch that server and session.
type tmuxRouter struct {
	mu        sync.Mutex
	routes    map[tmuxRoute]map[*tmuxBinding]struct{}
	observers []*TmuxObserver
}

func (r *tmuxRouter) add(b *tmuxBinding) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.routes[b.route] == nil {
		r.routes[b.route] = map[*tmuxBinding]struct{}{}
	}
	r.routes[b.route][b] = struct{}{}
}

func (r *tmuxRouter) remove(b *tmuxBinding) {
	r.mu.Lock()
	defer r.mu.Unlock()
	delete(r.routes[b.route], b)
	if len(r.routes[b.route]) == 0 {
		delete(r.routes, b.route)
	}
}

func (r *tmuxRouter) bindings(route tmuxRoute) []*tmuxBinding {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := make([]*tmuxBinding, 0, len(r.routes[route]))
	for b := range r.routes[route] {
		out = append(out, b)
	}
	return out
}

func (r *tmuxRouter) state(key tmuxwatch.ServerKey, session string, state tmuxwatch.State) {
	for _, b := range r.bindings(tmuxRoute{key, session}) {
		b.apply(state)
	}
	for _, o := range r.observing() {
		if o.State != nil {
			o.State(key, session, state)
		}
	}
}

func (r *tmuxRouter) notification(key tmuxwatch.ServerKey, session, pane, title, body string, state tmuxwatch.State) {
	for _, b := range r.bindings(tmuxRoute{key, session}) {
		b.notify(pane, title, body, state)
	}
	for _, o := range r.observing() {
		if o.Notification != nil {
			o.Notification(key, session, pane, title, body, state)
		}
	}
}

func (r *tmuxRouter) commandFinished(key tmuxwatch.ServerKey, session, pane string, state tmuxwatch.State) {
	for _, o := range r.observing() {
		if o.CommandFinished != nil {
			o.CommandFinished(key, session, pane, state)
		}
	}
}

func (r *tmuxRouter) stopped(key tmuxwatch.ServerKey, session string) {
	for _, o := range r.observing() {
		if o.Stopped != nil {
			o.Stopped(key, session)
		}
	}
}

func (r *tmuxRouter) ready(key tmuxwatch.ServerKey, session string, ready bool) {
	if ready {
		return
	}
	for _, b := range r.bindings(tmuxRoute{key, session}) {
		// The stream ended while the client may still be in front: another client ran
		// detach-client -a, or the session went away and the client moved on. The foreground
		// job is unchanged, so no edge would come; resolve again now. Only a stream that had
		// worked does this, so a watch that cannot start never loops.
		if b.teardown() {
			b.d.again()
		}
	}
}

var tmuxRouters sync.Map // *tmuxwatch.Hub -> *tmuxRouter

// NewTmuxHub returns a hub whose events reach the discoverers made with NewTmuxDiscoverer.
func NewTmuxHub() *tmuxwatch.Hub {
	router := &tmuxRouter{routes: map[tmuxRoute]map[*tmuxBinding]struct{}{}}
	hub := tmuxwatch.NewHub(tmuxwatch.Events{State: router.state, Ready: router.ready, Notification: router.notification, CommandFinished: router.commandFinished, Stopped: router.stopped})
	tmuxRouters.Store(hub, router)
	return hub
}

// SharedTmuxHub is the process's one hub.
var SharedTmuxHub = sync.OnceValue(NewTmuxHub)

// tmuxBinding is one tmux client a discoverer follows: the watch, the route and the registration.
type tmuxBinding struct {
	d        *tmuxDiscoverer
	member   foreground.Process
	route    tmuxRoute
	tty      string
	instance string
	binary   string // the client's tmux, which runs the watch

	gone atomic.Bool // the Service dropped the entry; set from the entry's closeFn, so it cannot lock

	mu        sync.Mutex // guards the fields below
	dead      bool
	release   func()
	regID     string
	last      []byte
	notifying tmuxNotifying
}

// apply publishes state as the binding's owned registration.
func (b *tmuxBinding) apply(state tmuxwatch.State) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.dead {
		return
	}
	r, anchor, ok := tmuxOwnedRequest(state, b.tty)
	if !ok { // the client's terminal is gone from the server
		b.teardownLocked()
		return
	}
	b.followSessionLocked(r.Tmux.SessionID)
	defer b.observeLocked(state)
	if b.gone.Swap(false) {
		b.regID, b.last = "", nil
	}
	fingerprint, _ := json.Marshal(struct {
		R Request
		A [4]any
	}{r, [4]any{anchor.panePID, anchor.paneTTY, anchor.paneID, anchor.command}})
	if b.regID != "" {
		if slices.Equal(fingerprint, b.last) {
			return
		}
		if err := b.d.s.updateOwned(b.regID, r, &anchor); err != nil {
			// A rejected update can leave the old entry up, and nothing else would ever remove it.
			b.d.s.Unregister(b.regID)
			b.regID, b.last = "", nil
			b.d.s.notifyTmuxPane(TmuxPane{ClientTTY: b.tty}, false)
			return
		}
		b.last = fingerprint
		b.d.s.notifyTmuxPane(anchor.pane(b.tty), true)
		return
	}
	session, ok := b.d.s.Session()
	if !ok {
		return
	}
	r.Address = Address{SessionAddress: session, ToolKind: "tmux", ToolInstanceID: b.instance, ToolGeneration: b.d.generation.Add(1)}
	reg, err := b.d.s.registerOwned(r, func() { b.gone.Store(true) }, anchor)
	if err != nil {
		return
	}
	b.regID, b.last = reg.RegistrationID, fingerprint
	b.d.s.notifyTmuxPane(anchor.pane(b.tty), true)
}

// followSessionLocked moves the binding's watch to the session its client now shows, after a
// switch-client: notifications and pane commands come only from the watched session. It waits
// until resolve has handed over the first watch, so no watch is ever dropped. Requires b.mu.
func (b *tmuxBinding) followSessionLocked(session string) {
	if session == b.route.session || b.release == nil {
		return
	}
	b.withdrawLocked()
	b.d.router.remove(b)
	previous := b.release
	b.route.session = session
	b.d.router.add(b)
	b.release = b.d.hub.Watch(b.route.key, session, b.binary)
	previous()
}

// teardown stops following the client and reports whether the binding had been live, that is
// had published the client at least once.
func (b *tmuxBinding) teardown() (wasLive bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	wasLive = !b.dead && b.last != nil
	b.teardownLocked()
	return wasLive
}

// teardownLocked stops following the client: no more events, no watch, no registration.
func (b *tmuxBinding) teardownLocked() {
	if b.dead {
		return
	}
	b.dead = true
	b.withdrawLocked()
	b.d.router.remove(b)
	if b.release != nil {
		b.release()
	}
	if b.regID != "" {
		b.d.s.Unregister(b.regID)
		b.d.s.notifyTmuxPane(TmuxPane{ClientTTY: b.tty}, false)
	}
	b.d.mu.Lock()
	if b.d.cur == b {
		b.d.cur = nil
	}
	b.d.mu.Unlock()
}

// tmuxOwnedRequest builds the registration context for the human client on tty from state, the
// way the plugin's monitor builds it, plus the pane the client shows.
func tmuxOwnedRequest(state tmuxwatch.State, tty string) (Request, tmuxAnchor, bool) {
	var client *tmuxwatch.ClientRow
	for i := range state.Clients {
		if c := &state.Clients[i]; !c.Control && c.TTY == tty {
			client = c
			break
		}
	}
	if client == nil {
		return Request{}, tmuxAnchor{}, false
	}
	tmux := &Tmux{ServerID: strconv.Itoa(state.Server.PID), SessionID: client.SessionID, WindowID: client.WindowID, PaneID: client.PaneID, Targets: []Target{}}
	if !validTmux(tmux) || !validPath(tty) {
		return Request{}, tmuxAnchor{}, false
	}
	tmux.Targets = tmuxPaneTargets(state.Panes, tmux)
	r := Request{SocketPath: state.Server.Socket, ClientID: tty, Tmux: tmux, Buffers: []string{}}
	if validPath(client.CWD) {
		cwd := client.CWD
		r.CWD = &cwd
	}
	var anchor tmuxAnchor
	for _, pane := range state.Panes {
		if pane.PaneID == client.PaneID {
			anchor = tmuxAnchor{pane.PID, pane.TTY, pane.PaneID, pane.Command}
			break
		}
	}
	return r, anchor, true
}

type tmuxDiscoverer struct {
	s *Service
	// instance names this discoverer's registrations; one per discoverer, not per client, keeps
	// the service's generation table from filling up as clients come and go.
	instance   string
	hub        *tmuxwatch.Hub
	router     *tmuxRouter
	generation atomic.Uint64

	mu     sync.Mutex // guards the fields below
	closed bool
	gen    uint64 // counts Foreground calls; a resolve whose number is stale drops its result
	cancel context.CancelFunc
	cur    *tmuxBinding
	last   foreground.Identity // the latest foreground job, for again
}

// NewTmuxDiscoverer finds the tmux client in a pane's foreground and registers it on s as an
// owned tmux entry kept current through hub, which must come from NewTmuxHub. It stops when s closes.
func NewTmuxDiscoverer(s *Service, hub *tmuxwatch.Hub) foreground.Discoverer {
	router, ok := tmuxRouters.Load(hub)
	if !ok {
		panic("remotetool: NewTmuxDiscoverer needs a hub from NewTmuxHub")
	}
	d := &tmuxDiscoverer{s: s, instance: token(), hub: hub, router: router.(*tmuxRouter)}
	s.OnClose(d.close)
	return d
}

func (d *tmuxDiscoverer) close() {
	d.mu.Lock()
	d.closed = true
	if d.cancel != nil {
		d.cancel()
	}
	cur := d.cur
	d.mu.Unlock()
	if cur != nil {
		cur.teardown()
	}
}

// Foreground never blocks: it supersedes any resolve in flight and starts one for id.
func (d *tmuxDiscoverer) Foreground(id foreground.Identity) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.closed {
		return
	}
	d.last = id
	d.startLocked()
}

// again resolves the latest foreground job once more, when nothing follows it.
func (d *tmuxDiscoverer) again() {
	d.mu.Lock()
	defer d.mu.Unlock()
	if !d.closed && d.cur == nil {
		d.startLocked()
	}
}

// startLocked supersedes any resolve in flight with one for d.last. Requires d.mu.
func (d *tmuxDiscoverer) startLocked() {
	if d.cancel != nil {
		d.cancel()
	}
	ctx, cancel := context.WithCancel(context.Background())
	d.cancel = cancel
	d.gen++
	go d.resolve(ctx, d.gen, d.last)
}

func (d *tmuxDiscoverer) current(gen uint64) bool {
	return !d.closed && d.gen == gen
}

func (d *tmuxDiscoverer) resolve(ctx context.Context, gen uint64, id foreground.Identity) {
	member, found := tmuxMember(id)
	d.mu.Lock()
	if !d.current(gen) {
		d.mu.Unlock()
		return
	}
	cur := d.cur
	if found && cur != nil && cur.member == member {
		d.mu.Unlock()
		return
	}
	// Drop it before the lock does, so a newer resolve for the same client binds again
	// instead of keeping the binding torn down below.
	d.cur = nil
	d.mu.Unlock()
	if cur != nil {
		cur.teardown()
	}
	if !found {
		return
	}
	client, err := resolveTmuxClient(ctx, member)
	if err != nil {
		return
	}
	b := &tmuxBinding{d: d, member: member, tty: client.tty, instance: d.instance, binary: client.binary,
		route: tmuxRoute{tmuxwatch.ServerKey{Socket: client.socket, PID: client.serverPID}, client.session}}
	d.mu.Lock()
	if !d.current(gen) {
		d.mu.Unlock()
		return
	}
	d.cur = b
	d.router.add(b) // before the lock drops, so a teardown always finds the route it must remove
	d.mu.Unlock()
	release := d.hub.Watch(b.route.key, b.route.session, client.binary)
	b.mu.Lock()
	if b.dead {
		release()
	} else {
		b.release = release
	}
	b.mu.Unlock()
}

// tmuxMember picks the tmux client out of a foreground job. The executable decides; the kernel
// may withhold it, and then argv[0] does.
func tmuxMember(id foreground.Identity) (foreground.Process, bool) {
	for _, m := range id.Members {
		name := filepath.Base(m.Exe)
		if m.Exe == "" {
			if argv, _, err := procinfo.Args(m.PID, tmuxArgsLimit); err == nil && len(argv) > 0 {
				name = filepath.Base(argv[0])
			}
		}
		if name == "tmux" {
			return m, true
		}
	}
	return foreground.Process{}, false
}

type tmuxClient struct {
	socket, binary, session, tty string
	serverPID                    int
}

// resolveTmuxClient names the server, session and terminal of the tmux client process member. It
// fails closed: unless exactly one human client of one trusted socket has that PID, it fails.
func resolveTmuxClient(ctx context.Context, member foreground.Process) (tmuxClient, error) {
	argv, env, err := procinfo.Args(member.PID, tmuxArgsLimit)
	if err != nil {
		return tmuxClient{}, err
	}
	binary := member.Exe
	if binary == "" {
		if binary, err = tmuxResolver().Tmux(ctx, 0); err != nil {
			return tmuxClient{}, err
		}
	}
	var hits []tmuxClient
	for _, socket := range tmuxSocketCandidates(argv, env, os.Geteuid()) {
		if checkTmuxSocket(socket) != nil {
			continue
		}
		queryCtx, cancel := context.WithTimeout(ctx, tmuxQueryTimeout)
		output, err := toolpath.TmuxCommand(queryCtx, binary, "-S", socket, "list-clients", "-F",
			"#{client_pid} #{client_tty} #{client_control_mode} #{pid} #{session_id}").Output()
		cancel()
		if err != nil {
			continue
		}
		for _, row := range strings.Split(string(output), "\n") {
			f := strings.Fields(row)
			if len(f) != 5 || f[2] != "0" {
				continue
			}
			clientPID, e1 := strconv.Atoi(f[0])
			serverPID, e2 := strconv.Atoi(f[3])
			hit := tmuxClient{socket: socket, binary: binary, session: f[4], tty: f[1], serverPID: serverPID}
			// Two candidate paths can name one socket ($TMUX holds the resolved path, the label /tmp).
			same := func(other tmuxClient) bool { return other.serverPID == hit.serverPID && other.tty == hit.tty }
			if e1 == nil && e2 == nil && clientPID == member.PID && !slices.ContainsFunc(hits, same) {
				hits = append(hits, hit)
			}
		}
	}
	if len(hits) != 1 || ctx.Err() != nil {
		return tmuxClient{}, errors.New("tmux client not identified")
	}
	if info, err := procinfo.Read(member.PID); err != nil || info.Start != member.Start {
		return tmuxClient{}, errors.New("tmux client changed")
	}
	return hits[0], nil
}

// checkTmuxSocket accepts a socket only when nothing another user controls lies on its path.
func checkTmuxSocket(path string) error {
	if err := nvimrpc.CheckParents(path); err != nil {
		return err
	}
	if !ownedSocket(path) {
		return errors.New("not a socket owned by this user")
	}
	return nil
}

// tmuxSocketCandidates lists the sockets a tmux client with this argv and environment could be
// attached to. -S and -L win over $TMUX; a relative -S names no socket we can vouch for.
func tmuxSocketCandidates(argv, env []string, euid int) []string {
	var path, label string
	for i := 1; i < len(argv); i++ {
		arg := argv[i]
		if len(arg) < 2 || arg[0] != '-' || arg == "--" {
			break
		}
		for j := 1; j < len(arg); j++ {
			if !strings.ContainsRune("cfLST", rune(arg[j])) {
				continue
			}
			value := arg[j+1:]
			if value == "" && i+1 < len(argv) {
				i++
				value = argv[i]
			}
			switch arg[j] {
			case 'S':
				path = value
			case 'L':
				label = value
			}
			break
		}
	}
	environment := func(name string) string {
		for _, entry := range env {
			if value, ok := strings.CutPrefix(entry, name+"="); ok {
				return value
			}
		}
		return ""
	}
	var candidates []string
	add := func(path string) {
		if filepath.IsAbs(path) && !slices.Contains(candidates, filepath.Clean(path)) {
			candidates = append(candidates, filepath.Clean(path))
		}
	}
	labelled := func(label string) {
		directory := environment("TMUX_TMPDIR")
		if directory == "" {
			directory = "/tmp"
		}
		add(filepath.Join(directory, "tmux-"+strconv.Itoa(euid), label))
	}
	switch {
	case path != "":
		add(path)
	case label != "":
		labelled(label)
	default:
		add(strings.Split(environment("TMUX"), ",")[0])
		labelled("default")
	}
	return candidates
}
