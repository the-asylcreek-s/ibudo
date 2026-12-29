package remoteservers

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func frontTestListener(t *testing.T) (net.Listener, string) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "ibudo-front-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	listener, err := net.Listen("unix", filepath.Join(dir, "ssh"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close() })
	return listener, dir
}

// startTestFront runs a front over a fake server. serve gets every channel that
// receives a request, with the request's first line; a greeted channel was
// answered "hello <id>" before that.
func startTestFront(t *testing.T, serve func(id int, greeted bool, line string, conn *net.UnixConn, rest io.Reader)) (string, func()) {
	t.Helper()
	listener, dir := frontTestListener(t)
	var channels sync.WaitGroup
	t.Cleanup(channels.Wait)
	t.Cleanup(func() { _ = listener.Close() })
	channels.Go(func() {
		for id := 0; ; id++ {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			channels.Go(func() {
				defer conn.Close()
				reader := bufio.NewReader(conn)
				line, err := reader.ReadString('\n')
				greeted := line == helloLine
				if greeted {
					_, _ = fmt.Fprintf(conn, "hello %d\n", id)
					line, err = reader.ReadString('\n')
				}
				if err == nil {
					serve(id, greeted, line, conn.(*net.UnixConn), reader)
				}
			})
		}
	})
	socket := filepath.Join(dir, "s")
	stop, err := startFront(socket, listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(stop)
	return socket, stop
}

func dialTestFront(t *testing.T, socket, send string) (*net.UnixConn, *bufio.Reader) {
	t.Helper()
	conn, err := net.Dial("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = conn.Close() })
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := io.WriteString(conn, send); err != nil {
		t.Fatal(err)
	}
	return conn.(*net.UnixConn), bufio.NewReader(conn)
}

func expectLine(t *testing.T, reader *bufio.Reader, want string) {
	t.Helper()
	if line, err := reader.ReadString('\n'); line != want {
		t.Fatalf("received %q (%v), want %q", line, err, want)
	}
}

func TestFrontChoosesChannelByFirstLine(t *testing.T) {
	t.Parallel()
	socket, _ := startTestFront(t, func(id int, greeted bool, line string, conn *net.UnixConn, _ io.Reader) {
		_, _ = fmt.Fprintf(conn, "%d %t %s", id, greeted, line)
	})

	const request = `{"op":"service", "service":{}}` + "\n"
	_, plain := dialTestFront(t, socket, request)
	var id int
	var greeted bool
	if _, err := fmt.Fscan(plain, &id, &greeted); err != nil || greeted {
		t.Fatalf("request went to a greeted channel: %t %v", greeted, err)
	}
	expectLine(t, plain, " "+request)

	app, reader := dialTestFront(t, socket, helloLine)
	if _, err := fmt.Fscanf(reader, "hello %d\n", &id); err != nil {
		t.Fatal(err)
	}
	if _, err := io.WriteString(app, "attach\n"); err != nil {
		t.Fatal(err)
	}
	expectLine(t, reader, fmt.Sprintf("%d true attach\n", id))
}

func TestFrontDeliversTheRestAfterTheAppEndsItsInput(t *testing.T) {
	t.Parallel()
	socket, _ := startTestFront(t, func(_ int, _ bool, line string, conn *net.UnixConn, rest io.Reader) {
		more, _ := io.ReadAll(rest)
		_, _ = fmt.Fprintf(conn, "got %s%s", line, more)
	})
	for _, greeting := range []string{"", helloLine} {
		// Everything in one write: nothing read along with the first line may be lost.
		app, reader := dialTestFront(t, socket, greeting+"request\npipelined")
		if err := app.CloseWrite(); err != nil {
			t.Fatal(err)
		}
		if greeting != "" {
			if _, err := reader.ReadString('\n'); err != nil {
				t.Fatal(err)
			}
		}
		if reply, err := io.ReadAll(reader); err != nil || string(reply) != "got request\npipelined" {
			t.Fatalf("reply = %q %v", reply, err)
		}
	}
}

func TestFrontDeliversWhatTheAppSentBeforeClosing(t *testing.T) {
	t.Parallel()
	// Fits the sockets and the front, so the app can close, but not the server's socket alone.
	input := "terminate\n" + strings.Repeat("x", 14<<10)
	received := make(chan string, 1)
	socket, _ := startTestFront(t, func(_ int, _ bool, line string, conn *net.UnixConn, rest io.Reader) {
		// Output nobody reads any more, sent before the server looks at its input again.
		_, _ = io.WriteString(conn, strings.Repeat("y", 1<<20))
		more, _ := io.ReadAll(rest)
		received <- line + string(more)
	})
	for _, greeting := range []string{"", helloLine} {
		app, _ := dialTestFront(t, socket, greeting+input)
		_ = app.Close()
		select {
		case got := <-received:
			if got != input {
				t.Fatalf("server received %d of %d bytes", len(got), len(input))
			}
		case <-time.After(5 * time.Second):
			t.Fatal("the end of the app's input never arrived")
		}
	}
}

func TestFrontStopsAnEndlessServerWhenTheAppCloses(t *testing.T) {
	t.Parallel()
	stopped := make(chan struct{})
	socket, _ := startTestFront(t, func(_ int, _ bool, _ string, conn *net.UnixConn, _ io.Reader) {
		for {
			if _, err := io.WriteString(conn, "more\n"); err != nil {
				close(stopped)
				return
			}
		}
	})
	app, reader := dialTestFront(t, socket, "request\n")
	expectLine(t, reader, "more\n")
	_ = app.Close()
	select {
	case <-stopped:
	case <-time.After(5 * time.Second):
		t.Fatal("the server still sends to a stream the app closed")
	}
}

func TestFrontKeepsSendingAfterTheServerEndsItsOutput(t *testing.T) {
	t.Parallel()
	received := make(chan string, 1)
	socket, _ := startTestFront(t, func(_ int, _ bool, _ string, conn *net.UnixConn, rest io.Reader) {
		_, _ = io.WriteString(conn, "done\n")
		_ = conn.CloseWrite()
		data, _ := io.ReadAll(rest)
		received <- string(data)
	})
	app, reader := dialTestFront(t, socket, "request\n")
	if reply, err := io.ReadAll(reader); err != nil || string(reply) != "done\n" {
		t.Fatalf("reply = %q %v", reply, err)
	}
	if _, err := io.WriteString(app, "late"); err != nil {
		t.Fatal(err)
	}
	if err := app.CloseWrite(); err != nil {
		t.Fatal(err)
	}
	select {
	case data := <-received:
		if data != "late" {
			t.Fatalf("server received %q", data)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("the end of the app's input never arrived")
	}
}

func TestFrontStopEndsStreamsAndRemovesSocket(t *testing.T) {
	t.Parallel()
	socket, stop := startTestFront(t, func(_ int, _ bool, _ string, conn *net.UnixConn, rest io.Reader) {
		_, _ = io.WriteString(conn, "open\n")
		_, _ = io.Copy(io.Discard, rest)
	})
	_, reader := dialTestFront(t, socket, "request\n")
	expectLine(t, reader, "open\n")
	stop()
	if _, err := reader.ReadByte(); err != io.EOF {
		t.Fatalf("stream after stop: %v", err)
	}
	if _, err := os.Lstat(socket); !os.IsNotExist(err) {
		t.Fatalf("front socket still exists: %v", err)
	}
}

func TestChannelPoolSkipsUnusableReadyChannels(t *testing.T) {
	t.Parallel()
	listener, _ := frontTestListener(t)
	pool := &channelPool{ctx: context.Background(), socket: listener.Addr().String(), fresh: make(chan *forwardChannel, 1)}
	for _, fixture := range []struct {
		name   string
		server func(net.Conn)
		usable bool
	}{
		{"open", func(net.Conn) {}, true},
		{"closed by the server", func(conn net.Conn) {
			// Close alone is not seen while a process another test is spawning
			// still holds the descriptor.
			_ = conn.(*net.UnixConn).CloseWrite()
			_ = conn.Close()
		}, false},
		{"unexpected data", func(conn net.Conn) { _, _ = io.WriteString(conn, "x") }, false},
	} {
		ready, err := pool.open(false)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = ready.Close() })
		server, err := listener.Accept()
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = server.Close() })
		fixture.server(server)
		pool.fresh <- ready
		taken, err := pool.take(false)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { _ = taken.Close() })
		if (taken == ready) != fixture.usable {
			t.Fatalf("%s: ready channel handed out = %t", fixture.name, taken == ready)
		}
		if taken != ready {
			// Take the replacement off the listener so the next case accepts its own.
			replacement, err := listener.Accept()
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = replacement.Close() })
		}
	}
}
