package main

import (
	"errors"
	"io"
	"net"
	"strconv"
	"sync"
	"time"
)

const relayDialTimeout = 5 * time.Second

// relayTarget names where a relay stream ends. Only "loopback" exists today.
type relayTarget struct {
	Kind string `json:"kind"`
	Host string `json:"host"`
	Port int    `json:"port"`
}

// serveRelay answers a relay request and, on success, pumps raw bytes between
// conn and the target until either side ends. It owns conn from here on.
func (s *server) serveRelay(conn net.Conn, r request) {
	backend, code := relayDial(r.Target)
	// The event writer leaves a short write deadline behind; a relay is long-lived.
	conn.SetDeadline(time.Time{})
	if code != "" {
		conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
		_ = writeEvent(conn, event{Type: "error", Code: code, Message: relayMessages[code]})
		return
	}
	defer backend.Close()
	if writeEvent(conn, event{Type: "relay"}) != nil {
		return
	}
	pumpRelay(conn, backend)
}

var relayMessages = map[string]string{
	"relay_refused":     "The relay target is not a loopback address.",
	"relay_invalid":     "The relay target is invalid.",
	"relay_unreachable": "The relay target did not accept the connection.",
}

// relayDial returns the backend connection, or an error code. It never resolves names.
func relayDial(target *relayTarget) (net.Conn, string) {
	if target == nil || target.Kind != "loopback" || target.Port < 1 || target.Port > 65535 {
		return nil, "relay_invalid"
	}
	port := strconv.Itoa(target.Port)
	var addresses []string
	if target.Host == "localhost" {
		// Many dev servers bind only ::1.
		addresses = []string{net.JoinHostPort("127.0.0.1", port), net.JoinHostPort("::1", port)}
	} else if ip := net.ParseIP(target.Host); ip != nil && ip.IsLoopback() {
		addresses = []string{net.JoinHostPort(ip.String(), port)}
	} else {
		return nil, "relay_refused"
	}
	for _, address := range addresses {
		if conn, err := net.DialTimeout("tcp", address, relayDialTimeout); err == nil {
			return conn, ""
		}
	}
	return nil, "relay_unreachable"
}

// pumpRelay copies both directions. A clean end of one direction half-closes the
// other side and waits for the rest; any other error closes both at once.
func pumpRelay(a, b net.Conn) {
	var closeOnce sync.Once
	closeBoth := func() {
		closeOnce.Do(func() {
			a.Close()
			b.Close()
		})
	}
	defer closeBoth()
	var wg sync.WaitGroup
	copyDirection := func(dst, src net.Conn) {
		defer wg.Done()
		_, err := io.Copy(dst, src)
		if err != nil && !errors.Is(err, net.ErrClosed) || !closeWrite(dst) {
			closeBoth()
		}
	}
	wg.Add(2)
	go copyDirection(b, a)
	go copyDirection(a, b)
	wg.Wait()
}

// closeWrite half-closes conn's write side and reports whether it could.
func closeWrite(conn net.Conn) bool {
	if c, ok := conn.(interface{ CloseWrite() error }); ok {
		return c.CloseWrite() == nil
	}
	return false
}
