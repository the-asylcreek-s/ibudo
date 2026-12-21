package tmuxwatch

import (
	"bytes"
	"io"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"ibudo-remote/internal/tmuxtest"
	"ibudo-remote/procinfo"
)

func eventually(t *testing.T, what string, condition func() bool) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for !condition() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(3 * time.Millisecond)
	}
}

// recorder keeps what a hub reports.
type recorder struct {
	mu     sync.Mutex
	states []State
	ready  []bool
}

func (r *recorder) events() Events {
	return Events{
		State: func(_ ServerKey, _ string, s State) { r.mu.Lock(); r.states = append(r.states, s); r.mu.Unlock() },
		Ready: func(_ ServerKey, _ string, ok bool) { r.mu.Lock(); r.ready = append(r.ready, ok); r.mu.Unlock() },
	}
}

func (r *recorder) last() (State, bool) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if len(r.states) == 0 {
		return State{}, false
	}
	return r.states[len(r.states)-1], true
}

func (r *recorder) count() int {
	r.mu.Lock()
	defer r.mu.Unlock()
	return len(r.states)
}

func (r *recorder) readyHistory() []bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return append([]bool(nil), r.ready...)
}

func (r *recorder) waitState(t *testing.T, what string, ok func(State) bool) State {
	t.Helper()
	var found State
	eventually(t, what, func() bool {
		s, has := r.last()
		found = s
		return has && ok(s)
	})
	return found
}

func gone(pid int) bool {
	info, err := procinfo.Read(pid)
	return err != nil || info.Inactive
}

func watchLab(t *testing.T) (*tmuxtest.Lab, *tmuxtest.Client, *Hub, *recorder, ServerKey, string) {
	t.Helper()
	lab := tmuxtest.New(t)
	client := lab.Attach("main")
	rec := &recorder{}
	hub := NewHub(rec.events())
	return lab, client, hub, rec, ServerKey{Socket: lab.Socket, PID: lab.ServerPID()}, lab.SessionID("main")
}

func TestWatchReportsClientsAndPanes(t *testing.T) {
	t.Parallel()
	lab, client, hub, rec, key, session := watchLab(t)
	release := hub.Watch(key, session, lab.Bin)
	defer release()
	state := rec.waitState(t, "first state", func(State) bool { return true })
	var human, control int
	for _, c := range state.Clients {
		if c.Control {
			control++
		} else if c.TTY == client.TTY && c.PID == client.PID && c.SessionID == session && c.PaneID != "" {
			human++
		}
	}
	if human != 1 || control != 1 {
		t.Fatalf("clients %+v, want the attached client and the control client", state.Clients)
	}
	if len(state.Panes) != 1 || state.Panes[0].PID <= 0 || !strings.HasPrefix(state.Panes[0].TTY, "/dev/") || !state.Panes[0].Active || state.Panes[0].SessionName != "main" || state.Panes[0].Command != "sleep" {
		t.Fatalf("panes %+v", state.Panes)
	}
	if history := rec.readyHistory(); len(history) != 1 || !history[0] {
		t.Fatalf("ready history %v, want [true]", history)
	}
}

func TestWatchSeesWorkingDirectoryChange(t *testing.T) {
	t.Parallel()
	lab, _, hub, rec, key, session := watchLab(t)
	release := hub.Watch(key, session, lab.Bin)
	defer release()
	rec.waitState(t, "first state", func(State) bool { return true })
	dir, err := filepath.EvalSymlinks(lab.Dir)
	if err != nil {
		t.Fatal(err)
	}
	lab.Tmux("new-window", "-d", "sh -c 'sleep 0.3; cd "+dir+"; exec sleep 300'")
	rec.waitState(t, "pane in "+dir, func(s State) bool {
		for _, p := range s.Panes {
			if p.CWD == dir {
				return true
			}
		}
		return false
	})
}

func TestWatchSeesCurrentCommandChange(t *testing.T) {
	t.Parallel()
	lab, _, hub, rec, key, session := watchLab(t)
	release := hub.Watch(key, session, lab.Bin)
	defer release()
	rec.waitState(t, "first state", func(State) bool { return true })
	lab.Tmux("respawn-pane", "-k", "-t", "main", "exec cat")
	rec.waitState(t, "pane running cat", func(s State) bool { return len(s.Panes) == 1 && s.Panes[0].Command == "cat" })
}

func TestStructuralBurstSharesOneList(t *testing.T) {
	t.Parallel()
	lab, _, hub, rec, key, session := watchLab(t)
	release := hub.Watch(key, session, lab.Bin)
	defer release()
	rec.waitState(t, "first state", func(State) bool { return true })
	hub.mu.Lock()
	st := hub.streams[streamKey{key, session}]
	hub.mu.Unlock()
	before := st.lists.Load()
	lab.Tmux("new-window", "-d", "sleep 300", ";", "new-window", "-d", "sleep 300", ";", "new-window", "-d", "sleep 300")
	rec.waitState(t, "four windows", func(s State) bool { return len(s.Panes) == 4 })
	if sent := st.lists.Load() - before; sent < 1 || sent > 2 {
		t.Fatalf("%d lists for one burst of window changes", sent)
	}
}

func TestStopsWhenLastHumanClientDetaches(t *testing.T) {
	t.Parallel()
	lab, client, hub, rec, key, session := watchLab(t)
	release := hub.Watch(key, session, lab.Bin)
	defer release()
	rec.waitState(t, "first state", func(State) bool { return true })
	controls := lab.ControlClients()
	if len(controls) != 1 {
		t.Fatalf("control clients %v", controls)
	}
	client.Detach()
	eventually(t, "ready(false)", func() bool {
		history := rec.readyHistory()
		return len(history) == 2 && !history[1]
	})
	eventually(t, "control client gone", func() bool { return gone(controls[0]) })
}

func TestReleaseKillsControlClientAndKeepsServer(t *testing.T) {
	t.Parallel()
	lab, client, hub, rec, key, session := watchLab(t)
	release := hub.Watch(key, session, lab.Bin)
	rec.waitState(t, "first state", func(State) bool { return true })
	controls := lab.ControlClients()
	release()
	eventually(t, "control client gone", func() bool { return gone(controls[0]) })
	if got := lab.ControlClients(); len(got) != 0 {
		t.Fatalf("control clients left: %v", got)
	}
	if lab.ServerPID() != key.PID || client.PID == 0 {
		t.Fatal("the watch disturbed the server")
	}
}

func TestSecondWatchSharesTheClientAndRefreshes(t *testing.T) {
	t.Parallel()
	lab, _, hub, rec, key, session := watchLab(t)
	first := hub.Watch(key, session, lab.Bin)
	rec.waitState(t, "first state", func(State) bool { return true })
	seen := rec.count()
	second := hub.Watch(key, session, lab.Bin)
	if got := len(lab.ControlClients()); got != 1 {
		t.Fatalf("%d control clients for two watches", got)
	}
	eventually(t, "state for the joiner", func() bool { return rec.count() > seen })
	controls := lab.ControlClients()
	first()
	time.Sleep(50 * time.Millisecond)
	if gone(controls[0]) {
		t.Fatal("first release stopped a client still watched")
	}
	second()
	eventually(t, "control client gone", func() bool { return gone(controls[0]) })
}

// A scripted stream: replies to our commands carry begin flag 1, the server's own flag 0.
func TestReadUsesOnlyOwnReplies(t *testing.T) {
	t.Parallel()
	rec := &recorder{}
	st := &stream{hub: NewHub(rec.events()), key: ServerKey{"/s", 1}, session: "$0"}
	const clients = "c\t10\t/dev/ttys001\t0\t$0\t@0\t%0\t/tmp"
	const control = "c\t11\t\t1\t$0\t@0\t%0\t/tmp"
	const pane = "p\t$0\t@0\t%0\tmain\tzsh\t0\t0\ttitle\t/tmp\t99\t/dev/ttys002\t1\t1\tzsh"
	input := strings.Join([]string{
		"%begin 1 1 0", clients, control, "%end 1 1 0",
		"%begin 1 2 0", pane, "%end 1 2 0",
		"%begin 1 3 1", clients, control, "%end 1 3 1",
		"%begin 1 4 1", "p\tbroken", "%end 1 4 1",
		"%output %0 hello",
		"%begin 1 5 1", clients, control, "%end 1 5 1",
		"%begin 1 6 1", pane, "%end 1 6 1",
		"%begin 1 7 1", clients, "%error 1 7 1",
		"%begin 1 8 1", pane, "%end 1 8 1",
		"%exit",
		"",
	}, "\n")
	st.read(strings.NewReader(input))
	if rec.count() != 1 {
		t.Fatalf("%d states, want 1 from the two own replies", rec.count())
	}
	state, _ := rec.last()
	if len(state.Clients) != 2 || len(state.Panes) != 1 || state.Panes[0].PID != 99 || state.Panes[0].Command != "zsh" || state.Panes[0].Title != "title" || state.Clients[0].CWD != "/tmp" {
		t.Fatalf("state %+v", state)
	}
}

func TestReadStopsWithoutHumanClient(t *testing.T) {
	t.Parallel()
	rec := &recorder{}
	st := &stream{hub: NewHub(rec.events()), key: ServerKey{"/s", 1}, session: "$0"}
	input := strings.Join([]string{
		"%begin 1 1 1", "c\t11\t\t1\t$0\t@0\t%0\t/tmp", "%end 1 1 1",
		"%begin 1 2 1", "p\t$0\t@0\t%0\tmain\tzsh\t0\t0\ttitle\t/tmp\t99\t/dev/ttys002\t1\t1\tzsh", "%end 1 2 1",
		"%begin 1 3 1", "%end 1 3 1", // would be read next if the stream went on
		"",
	}, "\n")
	st.read(strings.NewReader(input))
	if rec.count() != 0 {
		t.Fatal("a state without a human client was reported")
	}
}

func TestStructuralNotificationsShareOneList(t *testing.T) {
	t.Parallel()
	st := &stream{hub: NewHub(Events{}), key: ServerKey{"/s", 1}, session: "$0"}
	st.read(strings.NewReader(strings.Join([]string{
		"%window-add @1", "%layout-change @1 x", "%window-renamed @1 y", "%subscription-changed v $0 @0 0 %0 : x",
		"%output %0 ignored", "%begin 1 1 0", "%window-add @9", "%end 1 1 0", // inside a reply: not a notification
		"",
	}, "\n")))
	eventually(t, "the list", func() bool { return st.lists.Load() == 1 })
	time.Sleep(3 * coalesce)
	if got := st.lists.Load(); got != 1 {
		t.Fatalf("%d lists", got)
	}
}

type nopWriteCloser struct{ io.Writer }

func (nopWriteCloser) Close() error { return nil }

// A joining watch can start the dirty timer before run has the client's stdin; that list goes nowhere,
// and counting it would hold every later notification back for good.
func TestListSentBeforeTheClientStartsIsNotOutstanding(t *testing.T) {
	t.Parallel()
	st := &stream{hub: NewHub(Events{}), key: ServerKey{"/s", 1}, session: "$0"}
	st.sendList()
	if !st.settled() {
		t.Fatal("a list that was never written is outstanding")
	}
	var sent bytes.Buffer
	st.stdin = nopWriteCloser{&sent}
	st.sendList()
	if st.settled() || sent.String() != list {
		t.Fatalf("a written list is outstanding: settled=%v sent=%q", st.settled(), sent.String())
	}
}
