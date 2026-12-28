package server

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"ibudo-remote/foreground"
	"ibudo-remote/hosttools"
	"ibudo-remote/procinfo"
	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/hostapi"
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

// localForegroundRun reads the foreground job from this machine's kernel. The pane's own
// process is reported like any other job, so a pane that runs tmux or nvim directly (a launch
// command, or `exec tmux`) is found too; discoverers ignore a job without their tool in it.
//
// It also settles the pane's kernel-CWD fallback, for a pane whose shell in front reports no
// directory of its own.
func (s *server) localForegroundRun(t *terminal, tools *hosttools.Session) func() {
	return func() {
		pgid := ttyForegroundGroup(t.master)
		if pgid <= 0 {
			return
		}
		leader, err := procinfo.Read(pgid)
		if err != nil {
			return
		}
		if identity, err := foreground.Identify(leader); err == nil {
			tools.ObserveForeground(identity)
		}
		s.applyKernelCWD(t, leader)
	}
}

// applyKernelCWD asks the kernel for the directory of the shell in front when that shell is not
// the pane's reporting shell, and publishes it as the pane's directory until the next report. An
// OSC 7 that lands while the kernel is read wins: the generation it bumps no longer matches.
// So does one naming the same directory, which a nested shell that reports sends with the path
// it was given (/tmp, a symlinked repository) where the kernel knows only the physical one.
func (s *server) applyKernelCWD(t *terminal, leader procinfo.Info) {
	t.mu.Lock()
	if t.emu == nil || t.exited {
		t.mu.Unlock()
		return
	}
	generation, report := t.cwdGeneration, t.emu.PWDReport()
	t.mu.Unlock()
	fallback := foreground.SystemCWDKernel().KernelCWD(leader, t.pid, report != "")
	if fallback != "" && report != "" {
		if physical, err := filepath.EvalSymlinks(uploadReportedPath(report)); err == nil && physical == fallback {
			fallback = ""
		}
	}
	t.mu.Lock()
	if t.emu == nil || t.exited || t.cwdGeneration != generation || t.fallbackCWD == fallback {
		t.mu.Unlock()
		return
	}
	t.fallbackCWD = fallback
	t.metadata.CWD = fallback
	if fallback == "" {
		t.metadata.CWD = t.emu.PWDReport()
	}
	t.mu.Unlock()
	s.publishTerminalMetadata(t)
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
		// The helper tells its tool discoverers itself; the reply carries the kernel-CWD fallback.
		process, err := primary.Foreground(ctx, locator)
		if errors.Is(err, sshclient.ErrRequestBudget) {
			primary.Close()
		}
		if err == nil {
			s.setSSHFallbackCWD(ref, helper, process.CWD)
		}
	}
}

// setSSHFallbackCWD publishes the helper's fallback on the connection's helper snapshot. The
// helper decides; a value that is not an absolute, printable path is treated as none.
func (s *server) setSSHFallbackCWD(ref managedTerminalReference, helper *sshHelperSession, cwd string) {
	if !foreground.ValidCWD(cwd) {
		cwd = ""
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	c := s.sshConnections[ref.ConnectionID]
	if c == nil || c.helper != helper || c.snapshot.Resource.Generation != ref.Generation ||
		c.snapshot.Helper == nil || c.snapshot.Helper.State != "ready" || c.snapshot.Helper.FallbackCWD == cwd {
		return
	}
	// Readers copy the connection snapshot and follow Helper outside s.mu, so replace it, never
	// write through it.
	helperSnapshot := *c.snapshot.Helper
	helperSnapshot.FallbackCWD = cwd
	c.snapshot.Helper = &helperSnapshot
	s.recordSSHFolderLocked(c)
	if s.host != nil {
		s.host.invalidate(hostapi.DomainSSHConnections)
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
