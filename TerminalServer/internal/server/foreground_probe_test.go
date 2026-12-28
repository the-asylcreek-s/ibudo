package server

import (
	"os"
	"path/filepath"
	"slices"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"ibudo-remote/foreground"
	"ibudo-remote/sshclient"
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

// cwdPane attaches a pane whose shell is /bin/sh, which reports no directory of its own, and
// returns the pane and what the server published as its directory.
func cwdPane(t *testing.T) (c *wireClient, s *server, terminal *terminal, home string, published func() string) {
	t.Helper()
	s, home = hostToolFixture(t)
	s.hostEnv["SHELL"] = "/bin/sh"
	c = connectTest(t, s)
	const id = "owner-kernel-cwd"
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, HostDefaults: true})
	c.kind(t, "snapshot")
	s.mu.Lock()
	terminal = s.terminals[id]
	s.mu.Unlock()
	<-terminal.toolsReady
	published = func() string {
		s.mu.Lock()
		defer s.mu.Unlock()
		return s.terminalMetadata[id].CWD
	}
	return c, s, terminal, home, published
}

// probe runs one foreground probe to the end.
func probe(t *testing.T, s *server, terminal *terminal) {
	t.Helper()
	s.foregroundEdge(terminal.id)
	waitFor(t, "the probe to finish", func() bool {
		terminal.probe.mu.Lock()
		defer terminal.probe.mu.Unlock()
		return !terminal.probe.running
	})
}

func TestLocalKernelCWDFallbackAndOSC7(t *testing.T) {
	t.Parallel()
	c, s, terminal, home, published := cwdPane(t)
	sub, osc, other := filepath.Join(home, "sub"), filepath.Join(home, "osc"), filepath.Join(home, "other")
	waitFor(t, "the starting directory", func() bool { probe(t, s, terminal); return published() == home })

	// A shell that reports nothing: the kernel directory is the pane's directory.
	c.send(t, request{Op: "input", Data: []byte("mkdir " + sub + " " + osc + " " + other + " && cd sub\r")})
	waitFor(t, "cd sub", func() bool { probe(t, s, terminal); return published() == sub })

	// An OSC 7 wins, and a later probe does not overwrite it while the shell stays in front.
	c.send(t, request{Op: "input", Data: []byte("printf '\\033]7;file://localhost%s\\007' " + osc + "\r")})
	waitFor(t, "the OSC 7", func() bool { return published() == osc })
	for range 3 {
		probe(t, s, terminal)
	}
	if got := published(); got != osc {
		t.Fatalf("a later probe replaced the OSC 7 directory: %q", got)
	}

	// A subshell in front is followed by its own directory.
	c.send(t, request{Op: "input", Data: []byte("sh\r")})
	c.send(t, request{Op: "input", Data: []byte("cd " + other + "\r")})
	waitFor(t, "the subshell directory", func() bool { probe(t, s, terminal); return published() == other })

	// An OSC 7 that repeats the earlier value still replaces a committed fallback.
	c.send(t, request{Op: "input", Data: []byte("printf '\\033]7;file://localhost%s\\007' " + osc + "\r")})
	waitFor(t, "the repeated OSC 7", func() bool { return published() == osc })
	waitFor(t, "the subshell directory again", func() bool { probe(t, s, terminal); return published() == other })

	// Back in the pane's shell, the OSC 7 directory returns without a new report.
	c.send(t, request{Op: "input", Data: []byte("exit\r")})
	waitFor(t, "the OSC 7 directory again", func() bool { probe(t, s, terminal); return published() == osc })
}

// A nested shell that reports its directory keeps the path it reported, though the kernel names
// the same directory by its physical path.
func TestLocalKernelCWDFallbackKeepsANestedShellsOwnPath(t *testing.T) {
	t.Parallel()
	c, s, terminal, home, published := cwdPane(t)
	real, link := filepath.Join(home, "real"), filepath.Join(home, "link")
	if err := os.Mkdir(real, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(real, link); err != nil {
		t.Fatal(err)
	}
	c.send(t, request{Op: "input", Data: []byte("sh\r")})
	c.send(t, request{Op: "input", Data: []byte("cd " + link + " && printf '\\033]7;file://localhost%s\\007' \"$PWD\"\r")})
	waitFor(t, "the nested shell's OSC 7", func() bool { return published() == link })
	for range 3 {
		probe(t, s, terminal)
	}
	if got := published(); got != link {
		t.Fatalf("the kernel path replaced the reported one: %q", got)
	}
	// Elsewhere, without a report, the kernel directory still follows it.
	c.send(t, request{Op: "input", Data: []byte("cd " + home + "\r")})
	waitFor(t, "the nested shell's next directory", func() bool { probe(t, s, terminal); return published() == home })
}

func TestLocalKernelCWDFallbackIgnoresADeletedDirectory(t *testing.T) {
	t.Parallel()
	c, s, terminal, home, published := cwdPane(t)
	gone := filepath.Join(home, "gone")
	c.send(t, request{Op: "input", Data: []byte("mkdir " + gone + " && cd gone\r")})
	waitFor(t, "cd gone", func() bool { probe(t, s, terminal); return published() == gone })

	c.send(t, request{Op: "input", Data: []byte("rmdir " + gone + "\r")})
	waitFor(t, "the directory to be removed", func() bool {
		_, err := os.Stat(gone)
		return err != nil
	})
	probe(t, s, terminal)
	terminal.mu.Lock()
	fallback := terminal.fallbackCWD
	terminal.mu.Unlock()
	if fallback != "" || published() != gone {
		t.Fatalf("fallback %q, published %q; want no fallback and the previous %q", fallback, published(), gone)
	}
}

func TestSSHFallbackCWDIsPublishedOnTheHelperSnapshot(t *testing.T) {
	t.Parallel()
	helper := &sshHelperSession{}
	resource := sshConnectionResource{ConnectionID: "connection", Generation: "generation"}
	c := &sshConnection{helper: helper, snapshot: &sshConnectionSnapshot{State: sshConnected, Resource: resource, Helper: &sshHelperSnapshot{SessionID: "session", State: "ready"}}}
	s := &server{sshConnections: map[string]*sshConnection{"connection": c}}
	ref := managedTerminalReference{ConnectionID: "connection", Generation: "generation"}
	fallback := func() string {
		s.mu.Lock()
		defer s.mu.Unlock()
		return c.snapshot.Helper.FallbackCWD
	}

	s.setSSHFallbackCWD(ref, helper, "/srv/app")
	if got := fallback(); got != "/srv/app" {
		t.Fatalf("fallback = %q", got)
	}
	// A reply from a helper that is no longer the connection's changes nothing.
	s.setSSHFallbackCWD(ref, &sshHelperSession{}, "/elsewhere")
	if got := fallback(); got != "/srv/app" {
		t.Fatalf("stale helper changed the fallback to %q", got)
	}
	// A CWD event republishes the session's snapshot without losing the fallback.
	s.mu.Lock()
	s.publishSSHHelperLocked(c, sshHelperSnapshot{SessionID: "session", State: "ready"})
	s.mu.Unlock()
	if got := fallback(); got != "/srv/app" {
		t.Fatalf("republish lost the fallback: %q", got)
	}
	// A new helper session starts without one.
	s.mu.Lock()
	s.publishSSHHelperLocked(c, sshHelperSnapshot{SessionID: "next", State: "ready"})
	s.mu.Unlock()
	if got := fallback(); got != "" {
		t.Fatalf("new session kept the fallback: %q", got)
	}
	for _, invalid := range []string{"relative", "/a\nb"} {
		s.setSSHFallbackCWD(ref, helper, "/srv/app")
		s.setSSHFallbackCWD(ref, helper, invalid)
		if got := fallback(); got != "" {
			t.Fatalf("%q kept as %q", invalid, got)
		}
	}
}

func TestSSHFolderIsTheLastOneTheSessionReported(t *testing.T) {
	t.Parallel()
	helper := &sshHelperSession{}
	ref := managedTerminalReference{ConnectionID: "connection", Generation: "generation"}
	c := &sshConnection{helper: helper, snapshot: &sshConnectionSnapshot{State: sshConnected,
		Resource: sshConnectionResource{ConnectionID: ref.ConnectionID, Generation: ref.Generation}}}
	s := &server{sshConnections: map[string]*sshConnection{ref.ConnectionID: c}}
	publish := func(session, state string, cwd *sshclient.CWDEvent) {
		s.mu.Lock()
		defer s.mu.Unlock()
		s.publishSSHHelperLocked(c, sshHelperSnapshot{SessionID: session, State: state, CWD: cwd})
	}
	expect := func(step, want string) {
		t.Helper()
		s.mu.Lock()
		defer s.mu.Unlock()
		if got := c.snapshot.Folder; got != want {
			t.Fatalf("%s: folder = %q, want %q", step, got, want)
		}
	}
	shell := &sshclient.CWDEvent{Path: "/home/app"}

	publish("session", "ready", shell)
	expect("shell report", "/home/app")
	s.setSSHFallbackCWD(ref, helper, "/srv/nested")
	expect("nested shell", "/srv/nested")
	publish("session", "ready", shell)
	expect("shell report behind a nested shell", "/srv/nested")
	s.setSSHFallbackCWD(ref, helper, "")
	expect("back at the prompt", "/home/app")
	publish("session", "ready", nil)
	expect("no usable folder", "/home/app")
	publish("retry", "bootstrapping", nil)
	expect("helper retry", "/home/app")
	publish("retry", "unavailable", nil)
	expect("helper failure", "/home/app")
}
