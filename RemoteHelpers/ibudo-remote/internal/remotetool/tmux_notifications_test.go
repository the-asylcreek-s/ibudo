package remotetool

import (
	"os"
	"slices"
	"strings"
	"syscall"
	"testing"
)

func TestTmuxNotificationControlStreamEmitsEachOccurrence(t *testing.T) {
	t.Parallel()
	stream := `%output %0 \033]9;before attachment\007
%begin 0 1 0
%output %0 \033]9;command response\007
%end 0 1 0
%session-changed $0 current
%output %0 \033]777;notify;Build;
%output %1 \033]9;Other pane\007
%output %0 done\033
%output %0 \134
%output %0 \033Ptmux;\033\033]9;Wrapped\007\033\134
%output %0 \033Ptmux;\033\033]9;Wrapped\007\033\134
%exit
%output %0 \033]9;after exit\007`
	var events [][3]string
	var ready int
	readTmuxNotifications(strings.NewReader(stream), "$0", func() bool {
		ready++
		return true
	}, func(pane, title, body string) {
		events = append(events, [3]string{pane, title, body})
	})
	want := [][3]string{{"%1", "", "Other pane"}, {"%0", "Build", "done"}, {"%0", "", "Wrapped"}, {"%0", "", "Wrapped"}}
	if ready != 1 || !slices.Equal(events, want) {
		t.Fatalf("ready = %d, events = %v, want %v", ready, events, want)
	}
}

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
	rows := "client\t12\t0\t" + second + "\t$1\t%3\n" +
		"client\t12\t0\t" + first + "\t$0\t%4\n" +
		"client\t12\t0\t/dev/pts/0\t$0\t%3\n" +
		"pane\t%3\t$0\npane\t%3\t$1\n"
	for _, sample := range []struct {
		tty, session string
		owns, active bool
	}{{first, "$0", true, false}, {second, "$1", false, false}, {second, "$1", true, true}} {
		client := HostTmuxClient{socket, 12, sample.session, sample.tty}
		owns, active := selectTmuxNotificationOwner(rows, client, "%3", func(tty string) bool {
			return tmuxObserverReady(directory, socket, tty)
		})
		if owns != sample.owns || (owns && active != sample.active) {
			t.Fatalf("client %s owns=%v active=%v, expected %v %v", sample.tty, owns, active, sample.owns, sample.active)
		}
		if !sample.owns {
			// Closing the first helper's lease lets the remaining stream own
			// subsequent occurrences without coordinating over the network.
			_ = firstLock.Close()
		}
	}
}
