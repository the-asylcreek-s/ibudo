package network

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/tls"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"

	"github.com/coder/websocket"
)

type testSocketKey struct{}

// streams returns a dialler for pairs of connected streams over loopback TLS.
func streams(t *testing.T) func() (server, client *Conn) {
	t.Helper()
	accepted := make(chan *Conn, 1)
	listener := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{CompressionMode: compression})
		if err != nil {
			t.Error(err)
			return
		}
		accepted <- newConn(ws, r.Context().Value(testSocketKey{}).(net.Conn))
	}))
	listener.Config.ConnContext = func(ctx context.Context, conn net.Conn) context.Context {
		return context.WithValue(ctx, testSocketKey{}, conn.(*tls.Conn).NetConn())
	}
	listener.StartTLS()
	t.Cleanup(listener.Close)
	return func() (*Conn, *Conn) {
		t.Helper()
		client, _, err := dialTest(listener.URL, nil)
		if err != nil {
			t.Fatal(err)
		}
		server := <-accepted
		t.Cleanup(func() {
			server.Abort()
			client.Abort()
		})
		return server, client
	}
}

// dialTest opens a stream as a viewing Mac would, without checking the server's key.
func dialTest(url string, header http.Header) (*Conn, *http.Response, error) {
	var raw net.Conn
	transport := &http.Transport{
		TLSClientConfig: &tls.Config{InsecureSkipVerify: true},
		DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			conn, err := (&net.Dialer{}).DialContext(ctx, network, address)
			raw = conn
			return conn, err
		},
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	ws, response, err := websocket.Dial(ctx, url, &websocket.DialOptions{HTTPClient: &http.Client{Transport: transport}, HTTPHeader: header, CompressionMode: compression})
	if err != nil {
		return nil, response, err
	}
	return newConn(ws, raw), response, nil
}

type readResult struct {
	data []byte
	err  error
}

func readAll(conn net.Conn) <-chan readResult {
	result := make(chan readResult, 1)
	go func() {
		data, err := io.ReadAll(conn)
		result <- readResult{data, err}
	}()
	return result
}

func await[T any](t *testing.T, what string, result <-chan T) T {
	t.Helper()
	select {
	case value := <-result:
		return value
	case <-time.After(20 * time.Second):
		t.Fatalf("timed out waiting for %s", what)
		panic("unreachable")
	}
}

func expect(t *testing.T, conn net.Conn, want string) {
	t.Helper()
	data := make([]byte, len(want))
	if _, err := io.ReadFull(conn, data); err != nil || string(data) != want {
		t.Fatalf("read %q, %v; want %q", data, err, want)
	}
}

// As serveHost does: reply, close, and meanwhile the other side says it has no more input.
func TestReplySurvivesImmediateClose(t *testing.T) {
	t.Parallel()
	dial := streams(t)
	for i := range 200 {
		server, client := dial()
		if _, err := client.Write([]byte("request\n")); err != nil {
			t.Fatal(err)
		}
		expect(t, server, "request\n")
		// Half the runs leave the end of input unread.
		if i%2 == 0 {
			go server.Read(make([]byte, 1))
		}
		reply := readAll(client)
		// Fails harmlessly when the close has already arrived.
		go client.CloseWrite()
		if _, err := server.Write([]byte("reply\n")); err != nil {
			t.Fatal(err)
		}
		server.Close()
		if got := await(t, "reply", reply); got.err != nil || string(got.data) != "reply\n" {
			t.Fatalf("run %d: read %q, %v", i, got.data, got.err)
		}
	}
}

func TestLargeReplySurvivesClose(t *testing.T) {
	t.Parallel()
	server, client := streams(t)()
	reply := make([]byte, 5<<20)
	rand.Read(reply) // or it would be compressed to very little
	result := readAll(client)
	go client.CloseWrite()
	if _, err := server.Write(reply); err != nil {
		t.Fatal(err)
	}
	server.Close()
	if got := await(t, "reply", result); got.err != nil || !bytes.Equal(got.data, reply) {
		t.Fatalf("read %d of %d bytes, %v", len(got.data), len(reply), got.err)
	}
}

func TestCloseDoesNotWaitForAStuckPeer(t *testing.T) {
	t.Parallel()
	server, _ := streams(t)()
	read := readAll(server)
	wrote := make(chan error, 1)
	go func() {
		chunk := make([]byte, 1<<20)
		rand.Read(chunk) // or it would be compressed to very little
		for {
			if _, err := server.Write(chunk); err != nil {
				wrote <- err
				return
			}
		}
	}()
	started := time.Now()
	server.Close()
	if elapsed := time.Since(started); elapsed > time.Second {
		t.Fatalf("Close took %s", elapsed)
	}
	await(t, "the blocked write to fail", wrote)
	await(t, "the pending read to end", read)
}

func TestAbortEndsBothSides(t *testing.T) {
	t.Parallel()
	server, client := streams(t)()
	serverRead, clientRead := readAll(server), readAll(client)
	server.Abort()
	for _, result := range []<-chan readResult{serverRead, clientRead} {
		if got := await(t, "read after abort", result); got.err == nil {
			t.Fatal("a cut stream ended as if it were complete")
		}
	}
}

func TestHalfClose(t *testing.T) {
	t.Parallel()
	dial := streams(t)
	for name, serverFirst := range map[string]bool{"server first": true, "client first": false} {
		t.Run(name, func(t *testing.T) {
			first, second := dial()
			if !serverFirst {
				first, second = second, first
			}
			if n, err := first.Write(nil); n != 0 || err != nil {
				t.Fatal(n, err)
			}
			if _, err := first.Write([]byte("question")); err != nil {
				t.Fatal(err)
			}
			if err := first.CloseWrite(); err != nil {
				t.Fatal(err)
			}
			if got := await(t, "end of input", readAll(second)); got.err != nil || string(got.data) != "question" {
				t.Fatalf("read %q, %v", got.data, got.err)
			}
			answer := readAll(first)
			if _, err := second.Write([]byte("answer")); err != nil {
				t.Fatal(err)
			}
			if err := second.CloseWrite(); err != nil {
				t.Fatal(err)
			}
			if got := await(t, "answer", answer); got.err != nil || string(got.data) != "answer" {
				t.Fatalf("read %q, %v", got.data, got.err)
			}
		})
	}
}

// relay_ssh.go ends a pending read this way.
func TestDeadlineEndsAPendingRead(t *testing.T) {
	t.Parallel()
	server, client := streams(t)()
	if _, err := client.Write([]byte("x")); err != nil {
		t.Fatal(err)
	}
	expect(t, server, "x")
	read := readAll(server)
	server.SetReadDeadline(time.Now().Add(20 * time.Millisecond))
	if got := await(t, "read deadline", read); !errors.Is(got.err, os.ErrDeadlineExceeded) {
		t.Fatal(got.err)
	}
}

func TestCloseAfterAnExpiredWriteDeadline(t *testing.T) {
	t.Parallel()
	server, client := streams(t)()
	if _, err := server.Write([]byte("event")); err != nil {
		t.Fatal(err)
	}
	server.SetWriteDeadline(time.Now().Add(-time.Second))
	result := readAll(client)
	server.Close()
	if got := await(t, "end of stream", result); got.err != nil || string(got.data) != "event" {
		t.Fatalf("read %q, %v", got.data, got.err)
	}
}
