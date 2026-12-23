package server

import (
	"cmp"
	"context"
	"fmt"
	"io"
	"net"
	"strconv"
	"sync"
	"time"
)

const relaySSHMaxPerConnection = 64

// relaySSHDrain is how long a client may stay after ssh has ended and its output is delivered.
const relaySSHDrain = 5 * time.Second

var relaySSHExecutable = "/usr/bin/ssh"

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
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		c.relays--
		s.mu.Unlock()
	}()

	prefix := []string{"-T", "-o", "BatchMode=yes", "-o", "LogLevel=ERROR", "-W", net.JoinHostPort(host, strconv.Itoa(target.Port))}
	execPath := cmp.Or(s.relaySSHExecutable, relaySSHExecutable)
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

	if writeEvent(conn, event{Type: "relay"}) != nil {
		return
	}
	pumpProcess(conn, p, target.Port, relaySSHDrain)
}

// pumpProcess copies conn to p.input and p.output to conn until both finish.
// A clean EOF closes the downstream write side; any other error closes both.
//
// ssh -W is silent on success and exits when the host refuses the channel, so a
// client that sent bytes and got none back is answered with a 502.
func pumpProcess(conn net.Conn, p *sshHelperProcess, port int, drain time.Duration) {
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
	sent := make(chan struct{})  // the client has sent its first byte
	ended := make(chan struct{}) // the client will send nothing more
	go func() {
		defer wg.Done()
		defer close(ended)
		buffer := make([]byte, 32<<10)
		input, first := io.Writer(p.input), true
		for {
			n, err := conn.Read(buffer)
			if n > 0 {
				if first {
					close(sent)
					first = false
				}
				// A dead ssh must not end the reading: unread input would
				// reset the connection and lose the 502.
				if _, writeErr := input.Write(buffer[:n]); writeErr != nil {
					input = io.Discard
				}
			}
			if err == io.EOF {
				p.input.Close()
				return
			}
			if err != nil {
				closeBoth()
				return
			}
		}
	}()
	go func() {
		defer wg.Done()
		n, err := io.Copy(conn, p.output)
		if n == 0 && err == nil {
			// ssh ended by itself. The client's first bytes may still be on the way.
			select {
			case <-sent:
			case <-ended:
			case <-time.After(time.Second):
			}
			select {
			case <-sent:
			default:
				// A browser's unused connection.
				closeBoth()
				return
			}
			conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
			err = writeRelaySSHBadGateway(conn, port)
		}
		if err != nil || !closeWrite(conn) {
			closeBoth()
			return
		}
		select {
		case <-p.done:
			conn.SetReadDeadline(time.Now().Add(drain))
		case <-ended:
		}
	}()
	wg.Wait()
}

func writeRelaySSHBadGateway(w io.Writer, port int) error {
	body := fmt.Sprintf("The SSH host did not open port %d, or closed it without a reply: "+
		"nothing listens there, or it forbids TCP forwarding (AllowTcpForwarding no).", port)
	_, err := fmt.Fprintf(w, "HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/plain; charset=utf-8\r\n"+
		"Content-Length: %d\r\nConnection: close\r\n\r\n%s", len(body), body)
	return err
}
