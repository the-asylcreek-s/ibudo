package remotetool

import (
	"os"
	"slices"
	"sync"
	"syscall"
	"testing"

	"ibudo-remote/foreground"
	"ibudo-remote/internal/tmuxtest"
	"ibudo-remote/tmuxwatch"
)

// Not parallel: a parallel test's fork inherits the lock fd until it execs,
// so the flock can outlive firstLock.Close() and the election sees it held.
func TestTmuxNotificationElectionAcrossLinkedSessions(t *testing.T) {
	directory := t.TempDir()
	const socket = "/tmux"
	hold := func(tty string) *os.File {
		t.Helper()
		lock, err := os.OpenFile(tmuxObserverLock(directory, socket, tty), os.O_CREATE|os.O_RDWR, 0600)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = lock.Close() })
		if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
			t.Fatal(err)
		}
		return lock
	}
	first, second := "/dev/pts/1", "/dev/pts/2"
	firstLock := hold(first)
	hold(second)
	// Pane %3 is linked into $0 and $1; the client on /dev/pts/0 runs no helper.
	state := tmuxwatch.State{
		Clients: []tmuxwatch.ClientRow{
			{TTY: second, SessionID: "$1", PaneID: "%3"},
			{TTY: first, SessionID: "$0", PaneID: "%4"},
			{TTY: "/dev/pts/0", SessionID: "$0", PaneID: "%3"},
			{Control: true, SessionID: "$0", PaneID: "%3"},
		},
		Panes: []tmuxwatch.PaneRow{{SessionID: "$0", PaneID: "%3"}, {SessionID: "$1", PaneID: "%3"}},
	}
	for _, sample := range []struct {
		tty, session string
		owns, active bool
	}{{first, "$0", true, false}, {second, "$1", false, false}, {second, "$1", true, true}} {
		owns, active := selectTmuxNotificationOwner(state, sample.tty, sample.session, "%3", func(tty string) bool {
			return tmuxObserverReady(directory, socket, tty)
		})
		if owns != sample.owns || (owns && active != sample.active) {
			t.Fatalf("client %s owns=%v active=%v, expected %v %v", sample.tty, owns, active, sample.owns, sample.active)
		}
		if !sample.owns {
			// Closing the first helper's lease lets the remaining client own
			// subsequent occurrences without coordinating over the network.
			_ = firstLock.Close()
		}
	}
	// A client that moved to another session than the one it observes owns nothing.
	if owns, _ := selectTmuxNotificationOwner(state, second, "$0", "%3", func(string) bool { return true }); owns {
		t.Fatal("a client outside its observed session owns notifications")
	}
}

// events collects what a Service emits for the app.
type events struct {
	mu       sync.Mutex
	notified []TmuxNotification
	coverage []bool
}

func (e *events) emit(_ string, event any) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	switch v := event.(type) {
	case TmuxNotification:
		e.notified = append(e.notified, v)
	case TmuxNotificationCoverage:
		e.coverage = append(e.coverage, v.Covered)
	}
	return true
}

func (e *events) notifications() []TmuxNotification {
	e.mu.Lock()
	defer e.mu.Unlock()
	return slices.Clone(e.notified)
}

func (e *events) covered() []bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return slices.Clone(e.coverage)
}

// lockRoot is where helpers of one user keep their observer locks.
func lockRoot(t *testing.T) string {
	t.Helper()
	root, err := os.MkdirTemp("/tmp", "ibt-nroot-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(root) })
	return root
}

func notifyingService(t *testing.T, root string, hub *tmuxwatch.Hub) (*Service, *events) {
	t.Helper()
	s, _ := fixture(t)
	e := &events{}
	s.EnableTmuxNotifications(root, e.emit)
	s.Foreground().Add(NewTmuxDiscoverer(s, hub))
	return s, e
}

func TestDiscoveredTmuxReportsNotificationsAndCoverage(t *testing.T) {
	t.Parallel()
	lab := tmuxtest.New(t)
	s, e := notifyingService(t, lockRoot(t), NewTmuxHub())
	client := lab.Attach("main")
	s.Foreground().Update(tmuxIdentity(t, client))
	eventually(t, "coverage", func() bool { return slices.Equal(e.covered(), []bool{true}) })

	// The pane that prints is not the client's: the notification carries its id and Active false.
	pane := lab.Tmux("new-window", "-d", "-P", "-F", "#{pane_id}", `printf '\033]777;notify;Build;done\007'; sleep 300`)
	eventually(t, "the notification", func() bool { return len(e.notifications()) >= 1 })
	lab.Tmux("new-window", "-d", `printf '\033]9;again\007'; sleep 300`)
	eventually(t, "the second notification", func() bool { return len(e.notifications()) >= 2 })
	got := e.notifications()
	if len(got) != 2 || got[0].TmuxPaneID != pane || got[0].Title != "Build" || got[0].Body != "done" || got[0].Active || got[1].Body != "again" {
		t.Fatalf("notifications %+v", got)
	}
	if !got[0].Valid() {
		t.Fatalf("notification %+v does not validate", got[0])
	}

	s.Foreground().Update(tmuxIdentity(t, client)) // no change
	s.Foreground().Update(foreground.Identity{})
	eventually(t, "coverage withdrawn", func() bool { return slices.Equal(e.covered(), []bool{true, false}) })
}

// Two helpers whose clients watch one session share one control client; the lowest terminal
// reports, so a notification reaches the app once however many helpers saw it.
func TestHelpersSharingAWatchReportOnce(t *testing.T) {
	t.Parallel()
	lab := tmuxtest.New(t)
	hub := NewTmuxHub()
	root := lockRoot(t)
	first, firstEvents := notifyingService(t, root, hub)
	second, secondEvents := notifyingService(t, root, hub)
	a, b := lab.Attach("main"), lab.Attach("main")
	first.Foreground().Update(tmuxIdentity(t, a))
	second.Foreground().Update(tmuxIdentity(t, b))
	eventually(t, "both covered", func() bool {
		return slices.Equal(firstEvents.covered(), []bool{true}) && slices.Equal(secondEvents.covered(), []bool{true})
	})
	if got := len(lab.ControlClients()); got != 1 {
		t.Fatalf("%d control clients for two helpers", got)
	}
	lab.Tmux("new-window", "-d", `printf '\033]9;one\007'; sleep 300`)
	eventually(t, "the notification", func() bool {
		return len(firstEvents.notifications())+len(secondEvents.notifications()) >= 1
	})
	lab.Tmux("new-window", "-d", `printf '\033]9;two\007'; sleep 300`)
	eventually(t, "the second notification", func() bool {
		return len(firstEvents.notifications())+len(secondEvents.notifications()) >= 2
	})
	winner, loser := firstEvents, secondEvents
	if b.TTY < a.TTY {
		winner, loser = secondEvents, firstEvents
	}
	if got := winner.notifications(); len(got) != 2 || got[0].Body != "one" || got[1].Body != "two" {
		t.Fatalf("lowest client reported %+v", got)
	}
	if got := loser.notifications(); len(got) != 0 {
		t.Fatalf("the other helper reported %+v", got)
	}
}
