package server

import (
	"path/filepath"
	"slices"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-remote/foreground"
)

func waitFor(t *testing.T, what string, done func() bool) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for !done() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

func TestForegroundProbeRunsOncePerEdge(t *testing.T) {
	t.Parallel()
	var runs atomic.Int32
	probe := newForegroundProbe(func() { runs.Add(1) })
	probe.edge()
	waitFor(t, "the run", func() bool { return runs.Load() == 1 })
	probe.edge()
	waitFor(t, "the second run", func() bool { return runs.Load() == 2 })
}

func TestForegroundProbeEdgesDuringARunRerunOnce(t *testing.T) {
	t.Parallel()
	var runs atomic.Int32
	started, release := make(chan struct{}, 4), make(chan struct{})
	probe := newForegroundProbe(func() {
		runs.Add(1)
		started <- struct{}{}
		<-release
	})
	probe.edge()
	<-started
	for range 5 {
		probe.edge() // never blocks while the run is in flight
	}
	release <- struct{}{} // finishes the first run
	<-started             // the one rerun
	release <- struct{}{}
	waitFor(t, "the probe to go idle", func() bool {
		probe.mu.Lock()
		defer probe.mu.Unlock()
		return !probe.running
	})
	if got := runs.Load(); got != 2 {
		t.Fatalf("runs = %d, want 2", got)
	}
}

func TestForegroundProbeCloseStopsRuns(t *testing.T) {
	t.Parallel()
	var runs atomic.Int32
	started, release := make(chan struct{}, 1), make(chan struct{})
	probe := newForegroundProbe(func() {
		runs.Add(1)
		started <- struct{}{}
		<-release
	})
	probe.edge()
	<-started
	probe.edge() // dirty, but close wins
	probe.close()
	release <- struct{}{}
	waitFor(t, "the probe to go idle", func() bool {
		probe.mu.Lock()
		defer probe.mu.Unlock()
		return !probe.running
	})
	probe.edge()
	var nilProbe *foregroundProbe
	nilProbe.edge()
	nilProbe.close()
	if got := runs.Load(); got != 1 {
		t.Fatalf("runs = %d, want 1", got)
	}
}

type recordingDiscoverer struct {
	mu  sync.Mutex
	got []foreground.Identity
}

func (r *recordingDiscoverer) Foreground(i foreground.Identity) {
	r.mu.Lock()
	r.got = append(r.got, i)
	r.mu.Unlock()
}

func (r *recordingDiscoverer) calls() []foreground.Identity {
	r.mu.Lock()
	defer r.mu.Unlock()
	return slices.Clone(r.got)
}

func (r *recordingDiscoverer) sawSleep() bool {
	return slices.ContainsFunc(r.calls(), func(i foreground.Identity) bool {
		return slices.ContainsFunc(i.Members, func(p foreground.Process) bool { return p.Exe != "" && filepath.Base(p.Exe) == "sleep" })
	})
}

func TestLocalForegroundProbeSeesTheJobAndThePrompt(t *testing.T) {
	t.Parallel()
	s, _ := hostToolFixture(t)
	c := connectTest(t, s)
	const id = "owner-foreground"
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, HostDefaults: true})
	c.kind(t, "snapshot")
	s.mu.Lock()
	terminal := s.terminals[id]
	s.mu.Unlock()
	<-terminal.toolsReady
	recorder := &recordingDiscoverer{}
	terminal.tools.AddForegroundDiscoverer(recorder)

	s.foregroundEdge(id) // the shell is in front
	c.send(t, request{Op: "input", Data: []byte("sleep 30\r")})
	waitFor(t, "sleep in the foreground", func() bool {
		s.foregroundEdge(id)
		return recorder.sawSleep()
	})
	c.send(t, request{Op: "input", Data: []byte{3}})
	waitFor(t, "the prompt again", func() bool {
		s.foregroundEdge(id)
		// The pane's shell is reported as the job, without sleep.
		calls := recorder.calls()
		if len(calls) < 2 {
			return false
		}
		last := calls[len(calls)-1]
		return last.Leader.PID == terminal.pid && !slices.ContainsFunc(last.Members, func(p foreground.Process) bool { return filepath.Base(p.Exe) == "sleep" })
	})
}
