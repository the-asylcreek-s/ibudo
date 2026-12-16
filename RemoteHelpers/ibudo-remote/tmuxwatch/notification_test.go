package tmuxwatch

import (
	"slices"
	"strings"
	"sync"
	"testing"

	"ibudo-remote/internal/tmuxtest"
)

type note struct{ pane, title, body string }

// finishedPane marks a command-finished event in a noteRecorder's ordered list.
const finishedTitle = "\x00finished"

// noteRecorder keeps the notifications a hub reports, each with how many clients its state listed.
type noteRecorder struct {
	recorder
	notesMu sync.Mutex
	notes   []note
}

func (n *noteRecorder) events() Events {
	ev := n.recorder.events()
	ev.Notification = func(_ ServerKey, _ string, pane, title, body string, state State) {
		if len(state.Clients) == 0 {
			panic("notification without state")
		}
		n.notesMu.Lock()
		n.notes = append(n.notes, note{pane, title, body})
		n.notesMu.Unlock()
	}
	ev.CommandFinished = func(_ ServerKey, _ string, pane string, _ State) {
		n.notesMu.Lock()
		n.notes = append(n.notes, note{pane, finishedTitle, ""})
		n.notesMu.Unlock()
	}
	return ev
}

func (n *noteRecorder) all() []note {
	n.notesMu.Lock()
	defer n.notesMu.Unlock()
	return slices.Clone(n.notes)
}

// A scripted stream: output is read per pane, split sequences join, wrapped sequences unwrap, and
// nothing inside a command reply, before the first snapshot or after %exit counts.
func TestReadReportsNotificationsPerPane(t *testing.T) {
	t.Parallel()
	rec := &noteRecorder{}
	st := &stream{hub: NewHub(rec.events()), key: ServerKey{"/s", 1}, session: "$0"}
	input := strings.Join([]string{
		`%output %0 \033]9;before the snapshot\007`,
		"%begin 1 1 1",
		"c\t10\t/dev/ttys001\t0\t$0\t@0\t%0\t/tmp",
		"p\t$0\t@0\t%0\tmain\tzsh\t0\t0\ttitle\t/tmp\t99\t/dev/ttys002\t1\t1\tzsh",
		"p\t$0\t@0\t%1\tmain\tzsh\t0\t1\ttitle\t/tmp\t98\t/dev/ttys003\t0\t1\tzsh",
		"%end 1 1 1",
		`%output %0 \033]9;first\007`,
		"%begin 1 2 0",
		`%output %0 \033]9;inside a reply\007`,
		"%end 1 2 0",
		`%output %0 \033]777;notify;Build;`,
		`%output %1 \033]9;Other pane\007`,
		`%output %0 done\033`,
		`%output %0 \134`,
		`%output %0 \033Ptmux;\033\033]9;Wrapped\007\033\134`,
		`%extended-output %0 12 : \033]9;Extended\007`,
		`%output %0 \033]133;D;0\007`,
		"%begin 1 3 0",
		`%output %0 \033]133;D\007`,
		"%end 1 3 0",
		`%output %1 \033]133;A\007\033]133;D\007`,
		`%output nonsense \033]9;bad pane\007`,
		"%exit",
		`%output %0 \033]9;after exit\007`,
		"",
	}, "\n")
	st.read(strings.NewReader(input))
	want := []note{{"%0", "", "first"}, {"%1", "", "Other pane"}, {"%0", "Build", "done"}, {"%0", "", "Wrapped"}, {"%0", "", "Extended"}, {"%0", finishedTitle, ""}, {"%1", finishedTitle, ""}}
	if got := rec.all(); !slices.Equal(got, want) {
		t.Fatalf("notifications %v, want %v", got, want)
	}
}

// Two watches of one session share one control client, so a notification reaches the hub once.
func TestSharedWatchReportsEachNotificationOnce(t *testing.T) {
	t.Parallel()
	rec := &noteRecorder{}
	lab := tmuxtest.New(t)
	lab.Attach("main")
	hub := NewHub(rec.events())
	key, session := ServerKey{Socket: lab.Socket, PID: lab.ServerPID()}, lab.SessionID("main")
	first := hub.Watch(key, session, lab.Bin)
	defer first()
	second := hub.Watch(key, session, lab.Bin)
	defer second()
	rec.waitState(t, "first state", func(State) bool { return true })
	if got := len(lab.ControlClients()); got != 1 {
		t.Fatalf("%d control clients for two watches", got)
	}
	lab.Tmux("new-window", "-d", `printf '\033]9;hello\007'; sleep 300`)
	eventually(t, "the notification", func() bool { return len(rec.all()) >= 1 })
	lab.Tmux("new-window", "-d", `printf '\033]9;again\007'; sleep 300`)
	eventually(t, "the second notification", func() bool { return len(rec.all()) >= 2 })
	got := rec.all()
	if len(got) != 2 || got[0].body != "hello" || got[1].body != "again" {
		t.Fatalf("notifications %v, want hello then again, each once", got)
	}
}

func TestStoppedComesOnceForReleaseAndForEnd(t *testing.T) {
	t.Parallel()
	var mu sync.Mutex
	stopped := 0
	count := func() int { mu.Lock(); defer mu.Unlock(); return stopped }
	rec := &recorder{}
	ev := rec.events()
	ev.Stopped = func(ServerKey, string) { mu.Lock(); stopped++; mu.Unlock() }
	lab := tmuxtest.New(t)
	lab.Attach("main")
	hub := NewHub(ev)
	key, session := ServerKey{Socket: lab.Socket, PID: lab.ServerPID()}, lab.SessionID("main")
	release := hub.Watch(key, session, lab.Bin)
	rec.waitState(t, "first state", func(State) bool { return true })
	release()
	if count() != 1 {
		t.Fatalf("Stopped ran %d times by the time release returned", count())
	}
	release()

	again := hub.Watch(key, session, lab.Bin)
	defer again()
	eventually(t, "the restarted watch reports state", func() bool { return rec.count() >= 2 })
	lab.Tmux("kill-server")
	eventually(t, "Stopped after the server ends", func() bool { return count() == 2 })
}

// Output from a pane the snapshot does not list yet waits for the next snapshot, in order, and is
// dropped when that snapshot still lacks the pane.
func TestNotificationOfNewPaneWaitsForSnapshot(t *testing.T) {
	t.Parallel()
	rec := &noteRecorder{}
	st := &stream{hub: NewHub(rec.events()), key: ServerKey{"/s", 1}, session: "$0"}
	const client = "c\t10\t/dev/ttys001\t0\t$0\t@0\t%0\t/tmp"
	pane := func(id string) string {
		return "p\t$0\t@0\t" + id + "\tmain\tzsh\t0\t0\ttitle\t/tmp\t99\t/dev/ttys002\t1\t1\tzsh"
	}
	st.read(strings.NewReader(strings.Join([]string{
		"%begin 1 1 1", client, pane("%0"), "%end 1 1 1",
		`%output %1 \033]9;new pane\007`,
		`%output %0 \033]9;known pane\007`, // behind the new pane's, so it waits too
		`%output %7 \033]9;never listed\007`,
		"%begin 1 2 1", client, pane("%0"), pane("%1"), "%end 1 2 1",
		`%output %0 \033]9;later\007`,
		"%exit",
		"",
	}, "\n")))
	want := []note{{"%1", "", "new pane"}, {"%0", "", "known pane"}, {"%0", "", "later"}}
	if got := rec.all(); !slices.Equal(got, want) {
		t.Fatalf("notifications %v, want %v", got, want)
	}
}

// A real tmux pane printing OSC 133;D reports one finished command, and only the output outside a
// command reply counts.
func TestRealPaneCommandFinishedReportedOnce(t *testing.T) {
	t.Parallel()
	rec := &noteRecorder{}
	lab := tmuxtest.New(t)
	lab.Attach("main")
	hub := NewHub(rec.events())
	key, session := ServerKey{Socket: lab.Socket, PID: lab.ServerPID()}, lab.SessionID("main")
	release := hub.Watch(key, session, lab.Bin)
	defer release()
	rec.waitState(t, "first state", func(State) bool { return true })
	lab.Tmux("new-window", "-d", `printf '\033]133;A\007\033]133;D;0\007\033]9;marker\007'; sleep 300`)
	eventually(t, "the marker", func() bool { return len(rec.all()) >= 2 })
	got := rec.all()
	if len(got) != 2 || got[0].title != finishedTitle || got[1].body != "marker" {
		t.Fatalf("events %v, want one finished command then the marker", got)
	}
}
