package server

import (
	"bufio"
	"encoding/json"
	"io"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

func loopbackListener(t *testing.T) (*net.TCPListener, int) {
	t.Helper()
	l, err := net.ListenTCP("tcp", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	return l, l.Addr().(*net.TCPAddr).Port
}

func echoBackend(t *testing.T) int {
	t.Helper()
	l, port := loopbackListener(t)
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go func() {
				defer c.Close()
				io.Copy(c, c)
			}()
		}
	}()
	return port
}

func relayRequest(host string, port int) request {
	return request{Op: "relay", Target: &relayTarget{Kind: "loopback", Host: host, Port: port}}
}

// expectClosed fails unless the connection reaches EOF.
func expectClosed(t *testing.T, c *wireClient) {
	t.Helper()
	c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var b [1]byte
	if _, err := c.conn.Read(b[:]); err != io.EOF {
		t.Fatalf("connection not closed: %v", err)
	}
}

func TestRelayEcho(t *testing.T) {
	t.Parallel()
	port := echoBackend(t)
	for _, host := range []string{"localhost", "127.0.0.1"} {
		c := connectTest(t, testServer(t))
		c.send(t, request{Op: "hello"})
		c.kind(t, "hello")
		c.send(t, relayRequest(host, port))
		c.kind(t, "relay")
		c.conn.SetDeadline(time.Now().Add(5 * time.Second))
		if _, err := c.conn.Write([]byte("ping")); err != nil {
			t.Fatal(err)
		}
		got := make([]byte, 4)
		if _, err := io.ReadFull(c.conn, got); err != nil || string(got) != "ping" {
			t.Fatalf("%s: echo = %q, %v", host, got, err)
		}
	}
}

// A relay asked for while earlier replies are still being written starts with a
// clean raw stream: the event writer is stopped first, mid-write or not.
func TestRelayStartsCleanWithRepliesStillQueued(t *testing.T) {
	t.Parallel()
	port := echoBackend(t)
	c := connectTest(t, testServer(t))
	for range 3 {
		c.send(t, request{Op: "list"})
	}
	c.send(t, relayRequest("127.0.0.1", port))
	c.kind(t, "relay")
	c.conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := c.conn.Write([]byte("ping")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 4)
	if _, err := io.ReadFull(c.conn, got); err != nil || string(got) != "ping" {
		t.Fatalf("after the relay line read %q, %v", got, err)
	}
}

// Many dev servers bind only ::1, which is why localhost falls back to it.
func TestRelayLocalhostReachesIPv6OnlyBackend(t *testing.T) {
	t.Parallel()
	l, err := net.Listen("tcp", "[::1]:0")
	if err != nil {
		t.Skip("no IPv6 loopback:", err)
	}
	t.Cleanup(func() { l.Close() })
	port := l.Addr().(*net.TCPAddr).Port
	if busy, err := net.Listen("tcp", net.JoinHostPort("127.0.0.1", strconv.Itoa(port))); err == nil {
		busy.Close() // nothing listens on the IPv4 side of this port
	} else {
		t.Skip("the IPv4 side of the port is taken:", err)
	}
	go func() {
		if c, err := l.Accept(); err == nil {
			c.Write([]byte("six"))
			c.Close()
		}
	}()
	c := connectTest(t, testServer(t))
	c.send(t, relayRequest("localhost", port))
	c.kind(t, "relay")
	c.conn.SetDeadline(time.Now().Add(5 * time.Second))
	got := make([]byte, 3)
	if _, err := io.ReadFull(c.conn, got); err != nil || string(got) != "six" {
		t.Fatalf("read %q, %v", got, err)
	}
}

// A client that goes away ends the backend connection too.
func TestRelayClientCloseReachesBackend(t *testing.T) {
	t.Parallel()
	l, port := loopbackListener(t)
	ended := make(chan error, 1)
	go func() {
		c, err := l.Accept()
		if err != nil {
			ended <- err
			return
		}
		defer c.Close()
		c.SetReadDeadline(time.Now().Add(5 * time.Second))
		_, err = io.ReadAll(c)
		ended <- err
	}()
	c := connectTest(t, testServer(t))
	c.send(t, relayRequest("127.0.0.1", port))
	c.kind(t, "relay")
	c.conn.Close()
	if err := <-ended; err != nil {
		t.Fatalf("backend did not see the stream end: %v", err)
	}
}

func TestRelayBackendCloseReachesClientAsEOF(t *testing.T) {
	t.Parallel()
	l, port := loopbackListener(t)
	go func() {
		if c, err := l.Accept(); err == nil {
			c.Close()
		}
	}()
	c := connectTest(t, testServer(t))
	c.send(t, relayRequest("127.0.0.1", port))
	c.kind(t, "relay")
	expectClosed(t, c)
}

func TestRelayRefusesWithoutDialling(t *testing.T) {
	t.Parallel()
	l, port := loopbackListener(t)
	for _, tc := range []struct {
		name string
		req  request
		code string
	}{
		{"name", relayRequest("example.com", port), "relay_refused"},
		{"lan", relayRequest("192.168.1.5", port), "relay_refused"},
		{"wildcard", relayRequest("0.0.0.0", port), "relay_refused"},
		{"lookalike", relayRequest("localhost.evil.com", port), "relay_refused"},
		{"port zero", relayRequest("127.0.0.1", 0), "relay_invalid"},
		{"port too large", relayRequest("127.0.0.1", 70000), "relay_invalid"},
		{"ssh without paneID", request{Op: "relay", Target: &relayTarget{Kind: "ssh", Host: "127.0.0.1", Port: port}}, "relay_invalid"},
		{"unknown kind", request{Op: "relay", Target: &relayTarget{Kind: "other", Host: "127.0.0.1", Port: port}}, "relay_invalid"},
		{"no target", request{Op: "relay"}, "relay_invalid"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := connectTest(t, testServer(t))
			c.send(t, tc.req)
			c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
			var e event
			if err := c.decoder.Decode(&e); err != nil {
				t.Fatal(err)
			}
			if e.Type != "error" || e.Code != tc.code || e.Message == "" {
				t.Fatalf("reply = %+v, want error %s", e, tc.code)
			}
			expectClosed(t, c)
			l.SetDeadline(time.Now().Add(50 * time.Millisecond))
			if conn, err := l.Accept(); err == nil {
				conn.Close()
				t.Fatal("target was dialled")
			}
		})
	}
}

func TestRelayUnreachable(t *testing.T) {
	t.Parallel()
	const port = 1 // Nothing listens here, and no parallel test can be given it.
	c := connectTest(t, testServer(t))
	c.send(t, relayRequest("127.0.0.1", port))
	c.conn.SetReadDeadline(time.Now().Add(10 * time.Second))
	var e event
	if err := c.decoder.Decode(&e); err != nil {
		t.Fatal(err)
	}
	if e.Type != "error" || e.Code != "relay_unreachable" {
		t.Fatalf("reply = %+v", e)
	}
	expectClosed(t, c)
}

func TestRelayAdvertisedByOwner(t *testing.T) {
	t.Parallel()
	methods := func(owned bool) []string {
		s := testServer(t)
		var err error
		if s.host, err = newHostServices(s.dir, "relay"); err != nil {
			t.Fatal(err)
		}
		if owned {
			s.host.owner = s
		}
		var info hostapi.Info
		if err := json.Unmarshal(hostExchange(t, s, hostapi.Request{Version: 1, ID: "info", Method: "server.info"}).Result, &info); err != nil {
			t.Fatal(err)
		}
		return info.Methods
	}
	if !slices.Contains(methods(true), "relay.open") {
		t.Error("an owning server must advertise relay.open")
	}
	if slices.Contains(methods(false), "relay.open") {
		t.Error("a server without an owner must not advertise relay.open")
	}
}

// net.Pipe cannot half-close, so this one runs over a real Unix socket.
func TestRelayHalfClose(t *testing.T) {
	t.Parallel()
	dir, err := os.MkdirTemp("/tmp", "relay")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	unixListener, err := net.Listen("unix", filepath.Join(dir, "s"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { unixListener.Close() })
	s := testServer(t)
	go func() {
		if conn, err := unixListener.Accept(); err == nil {
			s.handle(conn)
		}
	}()

	// The backend answers only after it sees the client's end of stream.
	backend, port := loopbackListener(t)
	go func() {
		c, err := backend.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		received, _ := io.ReadAll(c)
		c.Write(append([]byte("got:"), received...))
	}()

	client, err := net.Dial("unix", unixListener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	client.SetDeadline(time.Now().Add(5 * time.Second))
	if err := json.NewEncoder(client).Encode(relayRequest("127.0.0.1", port)); err != nil {
		t.Fatal(err)
	}
	reader := bufio.NewReader(client)
	var reply event
	if line, err := reader.ReadBytes('\n'); err != nil || json.Unmarshal(line, &reply) != nil || reply.Type != "relay" {
		t.Fatalf("reply = %q, %v", line, err)
	}
	client.Write([]byte("ping"))
	client.(*net.UnixConn).CloseWrite()
	got, err := io.ReadAll(reader)
	if err != nil || string(got) != "got:ping" {
		t.Fatalf("after half-close read %q, %v", got, err)
	}
}
