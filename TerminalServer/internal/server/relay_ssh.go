package server

import (
	"cmp"
	"context"
	"io"
	"net"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

const relaySSHMaxPerConnection = 64

var (
	relaySSHExecutable = "/usr/bin/ssh"
	relaySSHGrace      = time.Second
)

// serveSSHRelay opens ssh -W over an SSH pane's existing ControlMaster and
// pumps raw bytes between conn and the child's stdio.
func (s *server) serveSSHRelay(conn net.Conn, target *relayTarget) {
	if target.PaneID == "" {
		writeRelayError(conn, "relay_invalid")
		return
	}
	host, code := relayLoopbackHost(target)
	if code != "" {
		writeRelayError(conn, code)
		return
	}

	s.mu.Lock()
	c := s.sshConnectionForPaneLocked(target.PaneID)
	if c == nil || c.snapshot.State != sshConnected || c.directory == "" {
		s.mu.Unlock()
		writeRelayError(conn, "relay_no_connection")
		return
	}
	if c.relays >= relaySSHMaxPerConnection {
		s.mu.Unlock()
		writeRelayError(conn, "relay_busy")
		return
	}
	c.relays++
	profile, directory := c.profile, c.directory
	skipGrace := c.relayOpened[target.Port]
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		c.relays--
		s.mu.Unlock()
	}()

	prefix := []string{"-T", "-o", "BatchMode=yes", "-o", "LogLevel=ERROR", "-W", net.JoinHostPort(host, strconv.Itoa(target.Port))}
	execPath := cmp.Or(s.relaySSHExecutable, relaySSHExecutable)
	grace := s.relaySSHGrace
	if grace == 0 {
		grace = relaySSHGrace
	}
	cmd, err := sshMuxCommand(execPath, profile, directory, prefix, nil)
	if err != nil {
		writeRelayError(conn, "relay_forward_failed")
		return
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	p, err := startSSHHelperCommand(ctx, cmd)
	if err != nil {
		writeRelayError(conn, "relay_forward_failed")
		return
	}
	defer p.Close()

	resetGrace := func() {
		if skipGrace {
			s.mu.Lock()
			delete(c.relayOpened, target.Port)
			s.mu.Unlock()
		}
	}

	// ssh -W is silent on success and exits quickly when the remote refuses the channel.
	if !skipGrace {
		timer := time.NewTimer(grace)
		select {
		case <-p.done:
			timer.Stop()
			writeRelayError(conn, "relay_forward_failed")
			return
		case <-timer.C:
		}
		s.mu.Lock()
		if c.relayOpened == nil {
			c.relayOpened = make(map[int]bool)
		}
		c.relayOpened[target.Port] = true
		s.mu.Unlock()
	} else {
		select {
		case <-p.done:
			resetGrace()
			writeRelayError(conn, "relay_forward_failed")
			return
		default:
		}
	}

	if writeEvent(conn, event{Type: "relay"}) != nil {
		return
	}
	pumpProcess(conn, p, resetGrace)
}

// pumpProcess copies conn to p.input and p.output to conn until both finish.
// A clean EOF closes the downstream write side; any error closes both.
func pumpProcess(conn net.Conn, p *sshHelperProcess, onEmptyOutput func()) {
	var closeOnce sync.Once
	closeBoth := func() {
		closeOnce.Do(func() {
			conn.Close()
			p.Close()
		})
	}
	defer closeBoth()
	var wg sync.WaitGroup
	wg.Add(2)
	var clientDone atomic.Bool
	go func() {
		defer wg.Done()
		_, err := io.Copy(p.input, conn)
		clientDone.Store(true)
		if err != nil || p.input.Close() != nil {
			closeBoth()
		}
	}()
	go func() {
		defer wg.Done()
		n, err := io.Copy(conn, p.output)
		// A refused forward ends by itself with no output. A browser's unused
		// connection also has none, but there the client leaves first.
		if n == 0 && err == nil && !clientDone.Load() {
			// Restore the grace before the client sees EOF and can try again.
			onEmptyOutput()
		}
		if err != nil || !closeWrite(conn) {
			closeBoth()
		}
	}()
	wg.Wait()
}
