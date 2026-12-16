// Package nvimdisc finds an unconfigured Neovim in a pane's foreground and registers it as an
// owned nvim tool on the pane's remotetool.Service, with no plugin on the editor's side. It
// follows the editor's working directory and buffer names (never their text) for as long as the
// editor runs.
package nvimdisc

import (
	"crypto/rand"
	"encoding/hex"
	"sync"
	"sync/atomic"
	"time"

	"ibudo-remote/foreground"
	"ibudo-remote/internal/remotetool"
)

// Discoverer follows at most one editor per Service. Its candidates come from two inputs, each
// kept until the next one replaces it: the pane's foreground job, and the active pane of a tmux
// client the tmux discoverer follows.
type Discoverer struct {
	s   *remotetool.Service
	sys system
	// instance names every registration this discoverer makes. One per discoverer, not per
	// editor, keeps the service's generation table from filling up as editors come and go.
	instance   string
	generation atomic.Uint64
	kick       chan struct{} // capacity 1: inputs changed, resolve again
	done       chan struct{}

	// retryDelays space the attempts to attach an editor that is in front but not reachable
	// yet: a freshly started Neovim's UI takes the screen before its server listens.
	retryDelays []time.Duration

	mu      sync.Mutex // guards the fields below
	closed  bool
	direct  foreground.Identity
	tmux    *remotetool.TmuxPane
	cur     *editor
	retry   target // the editor the pending retries are for
	retries int
}

var defaultRetryDelays = []time.Duration{100 * time.Millisecond, 250 * time.Millisecond, 500 * time.Millisecond, time.Second, 2 * time.Second}

// New returns a discoverer that registers on s and stops when s closes. It also listens for
// the tmux client's active pane, so s should have a tmux discoverer too.
func New(s *remotetool.Service) foreground.Discoverer {
	d := newDiscoverer(s, realSystem())
	go d.run()
	return d
}

// newDiscoverer leaves run to the caller, so a test can reconcile by hand.
func newDiscoverer(s *remotetool.Service, sys system) *Discoverer {
	d := &Discoverer{s: s, sys: sys, instance: token(), retryDelays: defaultRetryDelays, kick: make(chan struct{}, 1), done: make(chan struct{})}
	s.OnClose(d.close)
	s.OnTmuxPane(d.tmuxPane)
	return d
}

// Foreground records the pane's foreground job. It never blocks.
func (d *Discoverer) Foreground(id foreground.Identity) {
	d.mu.Lock()
	d.direct = id
	d.mu.Unlock()
	d.poke()
}

func (d *Discoverer) tmuxPane(pane remotetool.TmuxPane, present bool) {
	d.mu.Lock()
	switch {
	case present:
		d.tmux = &pane
	case d.tmux != nil && d.tmux.ClientTTY == pane.ClientTTY:
		d.tmux = nil
	}
	d.mu.Unlock()
	d.poke()
}

func (d *Discoverer) poke() {
	select {
	case d.kick <- struct{}{}:
	default:
	}
}

func (d *Discoverer) close() {
	d.mu.Lock()
	if d.closed {
		d.mu.Unlock()
		return
	}
	d.closed = true
	cur := d.cur
	d.mu.Unlock()
	close(d.done)
	if cur != nil {
		cur.release()
	}
}

// run is the one goroutine that attaches and detaches editors, so they never overlap.
func (d *Discoverer) run() {
	for {
		select {
		case <-d.done:
			return
		case <-d.kick:
			d.reconcile()
		}
	}
}

// reconcile makes the attached editor the one the latest inputs name.
func (d *Discoverer) reconcile() {
	d.mu.Lock()
	direct, tmux, cur := d.direct, d.tmux, d.cur
	d.mu.Unlock()
	want, ok := d.sys.target(direct, tmux)
	if cur != nil && ok && cur.target == want && !cur.stopped() {
		return
	}
	if cur != nil {
		cur.release()
	}
	if !ok {
		return
	}
	e := d.attach(want)
	if e == nil {
		d.retryLater(want)
		return
	}
	d.mu.Lock()
	if d.closed {
		d.mu.Unlock()
		e.release()
		return
	}
	d.cur = e
	d.mu.Unlock()
	if e.stopped() { // it went away before it was recorded
		e.release()
	}
}

// retryLater tries want again after the next delay, until the delays run out. Retries are
// counted per editor, so a new editor in front starts afresh; a pane with no editor in front
// never wakes up.
func (d *Discoverer) retryLater(want target) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.retry != want {
		d.retry, d.retries = want, 0
	}
	if d.closed || d.retries >= len(d.retryDelays) {
		return
	}
	time.AfterFunc(d.retryDelays[d.retries], d.poke)
	d.retries++
}

func token() string {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return ""
	}
	return hex.EncodeToString(b)
}
