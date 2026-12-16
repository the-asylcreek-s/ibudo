package remotetool

import (
	"crypto/rand"
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"syscall"

	"ibudo-remote/tmuxwatch"
)

// TmuxObserver receives what the shared hub sees on every session it watches, whichever
// discoverer asked for the watch. Callbacks run on the hub's goroutines and must not block.
type TmuxObserver struct {
	State        func(key tmuxwatch.ServerKey, session string, state tmuxwatch.State)
	Notification func(key tmuxwatch.ServerKey, session, pane, title, body string, state tmuxwatch.State)
	// CommandFinished comes for each OSC 133;D a pane of a watched session printed.
	CommandFinished func(key tmuxwatch.ServerKey, session, pane string, state tmuxwatch.State)
	// Stopped comes when a watched session's control client has ended; State comes again if it restarts.
	Stopped func(key tmuxwatch.ServerKey, session string)
}

// ObserveTmux adds o to the shared hub's receivers until stop runs.
func ObserveTmux(o TmuxObserver) (stop func()) {
	router, _ := tmuxRouters.Load(SharedTmuxHub())
	r := router.(*tmuxRouter)
	r.mu.Lock()
	r.observers = append(slices.Clone(r.observers), &o)
	r.mu.Unlock()
	return func() {
		r.mu.Lock()
		defer r.mu.Unlock()
		r.observers = slices.DeleteFunc(slices.Clone(r.observers), func(other *TmuxObserver) bool { return other == &o })
	}
}

func (r *tmuxRouter) observing() []*TmuxObserver {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.observers
}

// tmuxNotifications is where an SSH helper reports what its tmux client's panes print.
type tmuxNotifications struct {
	root string
	emit func(string, any) bool
}

// EnableTmuxNotifications is called before the ingress starts accepting requests. root holds the
// observer locks; emit queues an event for the app.
func (s *Service) EnableTmuxNotifications(root string, emit func(string, any) bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.tmuxNotifications = &tmuxNotifications{root: root, emit: emit}
}

func (s *Service) notificationConfig() *tmuxNotifications {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.tmuxNotifications
}

// tmuxNotifying is a binding's claim to report notifications: it holds the per-(socket, tty) lock
// while its control client sees its own client's session, and says so to the app as coverage.
type tmuxNotifying struct {
	lock    *os.File
	covered bool
	address SessionAddress // the address coverage was announced under
}

func (n *tmuxNotifications) sendCoverage(address SessionAddress, covered bool) {
	n.emit(TmuxNotificationCoveragePrefix+rand.Text(), TmuxNotificationCoverage{
		Method: TmuxNotificationCoverageMethod, Address: address, Covered: covered,
	})
}

// observeLocked updates the binding's coverage from state. The binding covers while the client it
// follows is in the watched session, and only one helper per client may hold that claim.
func (b *tmuxBinding) observeLocked(state tmuxwatch.State) {
	n := b.d.s.notificationConfig()
	if n == nil {
		return
	}
	address, configured := b.d.s.Session()
	covered := false
	for _, c := range state.Clients {
		if configured && !c.Control && c.TTY == b.tty && c.SessionID == b.route.session {
			covered = b.holdLock(n)
			break
		}
	}
	if !covered {
		b.releaseLock()
	}
	if b.notifying.covered && (!covered || b.notifying.address != address) {
		// A reconfigured service is a new address; the old one is told it lost coverage.
		b.notifying.covered = false
		n.sendCoverage(b.notifying.address, false)
	}
	if covered && !b.notifying.covered {
		b.notifying.covered, b.notifying.address = true, address
		n.sendCoverage(address, true)
	}
}

// withdrawLocked ends the binding's claim.
func (b *tmuxBinding) withdrawLocked() {
	b.releaseLock()
	if !b.notifying.covered {
		return
	}
	b.notifying.covered = false
	if n := b.d.s.notificationConfig(); n != nil {
		n.sendCoverage(b.notifying.address, false)
	}
}

// holdLock takes the lock that elects this helper's client among the helpers watching the same
// output. A lock another helper holds, or an insecure root, means no claim.
func (b *tmuxBinding) holdLock(n *tmuxNotifications) bool {
	if b.notifying.lock != nil {
		return true
	}
	directory := filepath.Join(n.root, "tmux-notification-observers")
	if !secureAsset(n.root, true) || privateDirectory(directory) != nil {
		return false
	}
	lock, err := os.OpenFile(tmuxObserverLock(directory, b.route.key.Socket, b.tty), os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW, 0600)
	if err != nil {
		return false
	}
	if syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil {
		lock.Close()
		return false
	}
	b.notifying.lock = lock
	return true
}

func (b *tmuxBinding) releaseLock() {
	if b.notifying.lock != nil {
		b.notifying.lock.Close()
		b.notifying.lock = nil
	}
}

// notify reports one notification the watched session's output carried, when this binding's
// client is the elected one for the pane.
func (b *tmuxBinding) notify(pane, title, body string, state tmuxwatch.State) {
	b.mu.Lock()
	defer b.mu.Unlock()
	n := b.d.s.notificationConfig()
	if b.dead || !b.notifying.covered || n == nil {
		return
	}
	directory := filepath.Join(n.root, "tmux-notification-observers")
	owns, active := selectTmuxNotificationOwner(state, b.tty, b.route.session, pane, func(tty string) bool {
		return tmuxObserverReady(directory, b.route.key.Socket, tty)
	})
	if !owns {
		return
	}
	id := rand.Text()
	n.emit(TmuxNotificationPrefix+id, TmuxNotification{
		Method: TmuxNotificationMethod, Address: b.notifying.address, OccurrenceID: id,
		TmuxPaneID: pane, Title: title, Body: body, Active: active,
	})
}

func tmuxObserverLock(directory, socket, tty string) string {
	key := sha256.Sum256([]byte(socket + "\x00" + tty))
	return filepath.Join(directory, fmt.Sprintf("%x", key))
}

func tmuxObserverReady(directory, socket, tty string) bool {
	lock, err := os.OpenFile(tmuxObserverLock(directory, socket, tty), os.O_RDONLY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return false
	}
	defer lock.Close()
	err = syscall.Flock(int(lock.Fd()), syscall.LOCK_SH|syscall.LOCK_NB)
	return err == syscall.EWOULDBLOCK
}

// selectTmuxNotificationOwner elects one live observer for pane by terminal, independently of
// focus. Different helpers can see the same output through separate clients, including panes
// linked into several sessions; all of them run this on the same state, so they agree.
// tty and session are the calling helper's client; ready says whether a client's helper observes.
func selectTmuxNotificationOwner(state tmuxwatch.State, tty, session, pane string, ready func(string) bool) (owns, active bool) {
	sessions := map[string]bool{}
	for _, p := range state.Panes {
		if p.PaneID == pane {
			sessions[p.SessionID] = true
		}
	}
	winner := ""
	for _, c := range state.Clients {
		if c.Control || !sessions[c.SessionID] {
			continue
		}
		if c.TTY == tty && c.SessionID != session {
			return false, false
		}
		if validPath(c.TTY) && (winner == "" || c.TTY < winner) && ready(c.TTY) {
			winner, active = c.TTY, c.PaneID == pane
		}
	}
	return winner == tty, active
}
