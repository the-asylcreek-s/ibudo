package server

import (
	"context"
	"errors"
	"os"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"ibudo-remote/foreground"
	"ibudo-remote/hosttools"
	"ibudo-remote/procinfo"
	"ibudo-remote/sshclient"
)

// foregroundProbe observes one terminal's foreground job when something suggests it changed.
// There are no timers: edge asks for a probe, a probe in flight reruns once when it ends, and
// a terminal that sees no edges runs none. A nil probe ignores every call.
type foregroundProbe struct {
	run func()

	mu      sync.Mutex
	running bool
	dirty   bool
	closed  bool
}

func newForegroundProbe(run func()) *foregroundProbe { return &foregroundProbe{run: run} }

// edge never blocks and takes no terminal or server lock.
func (p *foregroundProbe) edge() {
	if p == nil {
		return
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.closed {
		return
	}
	if p.running {
		p.dirty = true
		return
	}
	p.running = true
	go p.loop()
}

func (p *foregroundProbe) loop() {
	for {
		p.run()
		p.mu.Lock()
		if !p.dirty || p.closed {
			p.running, p.dirty = false, false
			p.mu.Unlock()
			return
		}
		p.dirty = false
		p.mu.Unlock()
	}
}

// close makes later edges no-ops. A probe in flight finishes without rerunning.
func (p *foregroundProbe) close() {
	if p == nil {
		return
	}
	p.mu.Lock()
	p.closed = true
	p.mu.Unlock()
}

// ttyForegroundGroup returns the foreground process group of the terminal behind master, or 0
// when the ioctl fails, for example after master is closed.
func ttyForegroundGroup(master *os.File) int {
	if master == nil {
		return 0
	}
	var group int32
	raw, err := master.SyscallConn()
	if err != nil {
		return 0
	}
	var errno syscall.Errno
	err = raw.Control(func(fd uintptr) {
		_, _, errno = syscall.Syscall(syscall.SYS_IOCTL, fd, syscall.TIOCGPGRP, uintptr(unsafe.Pointer(&group)))
	})
	if err != nil || errno != 0 {
		return 0
	}
	return int(group)
}

// localForegroundRun reads the foreground job from this machine's kernel. Its pane is a PTY
// this server owns, so the shell's own group means nothing runs in front of it.
func localForegroundRun(master *os.File, shellPID int, tools *hosttools.Session) func() {
	return func() {
		pgid := ttyForegroundGroup(master)
		switch {
		case pgid <= 0:
			return
		case pgid == shellPID:
			tools.ObserveForeground(foreground.Identity{})
			return
		}
		leader, err := procinfo.Read(pgid)
		if err != nil {
			return
		}
		if identity, err := foreground.Identify(leader); err == nil {
			tools.ObserveForeground(identity)
		}
	}
}

const sshForegroundTimeout = 2 * time.Second

// sshForegroundRun asks the pane's remote helper, which reads its own kernel and tells its
// discoverers. The pane's helper session can change across reconnects, so it is resolved on
// each run.
func (s *server) sshForegroundRun(ref managedTerminalReference) func() {
	return func() {
		s.mu.Lock()
		c := s.sshConnections[ref.ConnectionID]
		var helper *sshHelperSession
		locator := ""
		if c != nil && c.snapshot.Resource.Generation == ref.Generation && c.snapshot.State == sshConnected && c.cwdChannel != nil {
			helper, locator = c.helper, c.cwdChannel.Locator()
		}
		s.mu.Unlock()
		if helper == nil {
			return
		}
		helper.mu.Lock()
		primary := helper.primary
		helper.mu.Unlock()
		if primary == nil {
			return
		}
		ctx, cancel := context.WithTimeout(context.Background(), sshForegroundTimeout)
		defer cancel()
		// The helper acts on the answer itself; the reply is not needed here.
		if _, err := primary.Foreground(ctx, locator); errors.Is(err, sshclient.ErrRequestBudget) {
			primary.Close()
		}
	}
}

// foregroundEdge asks the terminal's probe to run. It takes s.mu only to find the terminal.
func (s *server) foregroundEdge(terminalID string) {
	s.mu.Lock()
	t := s.terminals[terminalID]
	s.mu.Unlock()
	if t != nil {
		t.probe.edge()
	}
}

// foregroundEdgeSSH is foregroundEdge for the terminal of an SSH connection.
func (s *server) foregroundEdgeSSH(connectionID string) {
	s.mu.Lock()
	var t *terminal
	if c := s.sshConnections[connectionID]; c != nil {
		t = s.terminals[c.snapshot.Resource.TerminalID]
	}
	s.mu.Unlock()
	if t != nil {
		t.probe.edge()
	}
}
