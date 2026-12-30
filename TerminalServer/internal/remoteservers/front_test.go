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
	"sync/atomic"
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

type testChannelHandler func(id int, greeted bool, line string, conn *net.UnixConn, rest io.Reader)

// serveTestForward stands in for one ssh forward. serve gets every channel that
// receives a request, with the request's first line; a greeted channel was
// answered with hello before that.
func serveTestForward(t *testing.T, listener net.Listener, hello func(id int) string, serve testChannelHandler) {
	t.Helper()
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
					_, _ = io.WriteString(conn, hello(id))
					line, err = reader.ReadString('\n')
				}
				if err == nil {
					serve(id, greeted, line, conn.(*net.UnixConn), reader)
				}
			})
		}
	})
}

func runTestFront(t *testing.T, hello func(id int) string, serve testChannelHandler) (string, *front) {
	t.Helper()
	listener, dir := frontTestListener(t)
	serveTestForward(t, listener, hello, serve)
	socket := filepath.Join(dir, "s")
	front, err := startFront(socket, testRoute(dialUnix(listener.Addr().String())))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(front.stop)
	return socket, front
}

// testRoute is a route with nothing to cut.
func testRoute(dial dialFunc) *route { return &route{dial: dial, end: func() {}} }

// startTestFront runs a front over a fake server that answers "hello <channel id>".
func startTestFront(t *testing.T, serve testChannelHandler) (string, func()) {
	t.Helper()
	socket, front := runTestFront(t, func(id int) string { return fmt.Sprintf("hello %d\n", id) }, serve)
	return socket, front.stop
}

// addTestBulk gives front a second fake forward until the returned end is called.
func addTestBulk(t *testing.T, front *front, hello func(id int) string, serve testChannelHandler) func() {
	t.Helper()
	listener, _ := frontTestListener(t)
	serveTestForward(t, listener, hello, serve)
	exited := make(chan struct{})
	var using sync.WaitGroup
	rt := front.current
	using.Go(func() { rt.useBulk(dialUnix(listener.Addr().String()), exited) })
	end := sync.OnceFunc(func() {
		close(exited)
		using.Wait()
	})
	t.Cleanup(end)
	eventually(t, func() bool { return rt.bulk.Load() != nil })
	return end
}

func eventually(t *testing.T, done func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !done() {
		if time.Now().After(deadline) {
			t.Fatal("condition not reached")
		}
		time.Sleep(2 * time.Millisecond)
	}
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

func TestFrontSharesStreamsBetweenTwoForwards(t *testing.T) {
	t.Parallel()
	hello := func(reply string) func(int) string { return func(int) string { return reply } }
	// Each forward answers with its name and everything it received.
	forward := func(name string) testChannelHandler {
		return func(_ int, _ bool, line string, conn *net.UnixConn, rest io.Reader) {
			more, _ := io.ReadAll(rest)
			_, _ = fmt.Fprintf(conn, "%s %s%s", name, line, more)
		}
	}
	socket, front := runTestFront(t, hello("run\n"), forward("typing"))
	expect := func(greet bool, request, want string) {
		t.Helper()
		send := request + "\nmore"
		if greet {
			send = helloLine + send
		}
		app, reader := dialTestFront(t, socket, send)
		if err := app.CloseWrite(); err != nil {
			t.Fatal(err)
		}
		if greet {
			expectLine(t, reader, "run\n")
		}
		if reply, err := io.ReadAll(reader); err != nil || string(reply) != want+" "+request+"\nmore" {
			t.Fatalf("%s (greeted %t) = %q %v, want it on %s", request, greet, reply, err, want)
		}
	}
	const transfer = `{"op":"service","service":{"method":"files.read"}}`
	const relay = `{"op":"relay"}`

	expect(false, transfer, "typing")
	expect(true, relay, "typing")

	end := addTestBulk(t, front, hello("run\n"), forward("bulk"))
	expect(false, transfer, "bulk")
	expect(false, relay, "bulk")
	expect(true, relay, "bulk")
	expect(false, `{"op":"service","service":{"method":"changes.wait"}}`, "typing")
	expect(false, `{"op":"service","service":{"method":"server.info"}}`, "typing")
	expect(false, `{"op":"session"}`, "typing")
	expect(false, `{"op":"context"}`, "typing")
	expect(true, `{"op":"attach"}`, "typing")
	expect(true, `{"op":"list"}`, "typing")
	expect(true, `{"op":"terminate"}`, "typing")

	end()
	expect(false, transfer, "typing")
	expect(true, relay, "typing")

	// The second forward comes back, but reaches another server run.
	end = addTestBulk(t, front, hello("another run\n"), forward("bulk"))
	expect(false, transfer, "bulk")
	expect(true, relay, "typing")
	end()

	// Its ssh stopped listening before the front noticed that it ended.
	front.current.bulk.Store(&channelPool{ctx: t.Context(), dial: dialUnix(socket + "-gone")})
	expect(false, transfer, "typing")
	expect(true, relay, "typing")
}

func TestFrontEndsAGreetedStreamThatAsksForNothing(t *testing.T) {
	t.Parallel()
	socket, stop := startTestFront(t, func(int, bool, string, *net.UnixConn, io.Reader) {})

	app, reader := dialTestFront(t, socket, helloLine)
	if _, err := reader.ReadString('\n'); err != nil {
		t.Fatal(err)
	}
	if err := app.CloseWrite(); err != nil {
		t.Fatal(err)
	}
	if rest, err := io.ReadAll(reader); err != nil || len(rest) != 0 {
		t.Fatalf("after the app ended its input: %q %v", rest, err)
	}

	_, idle := dialTestFront(t, socket, helloLine)
	if _, err := idle.ReadString('\n'); err != nil {
		t.Fatal(err)
	}
	stop()
	if _, err := idle.ReadByte(); err != io.EOF {
		t.Fatalf("idle stream after stop: %v", err)
	}
}

func TestFrontCountsWhatTheFirstForwardReceives(t *testing.T) {
	t.Parallel()
	reply := strings.Repeat("x", 64<<10)
	socket, front := runTestFront(t, func(int) string { return "run\n" },
		func(_ int, _ bool, _ string, conn *net.UnixConn, _ io.Reader) { _, _ = io.WriteString(conn, reply) })
	pool := front.current.typing
	greeted, err := pool.take(true)
	if err != nil {
		t.Fatal(err)
	}
	_ = greeted.Close()
	if got := pool.received.Load(); got != 0 {
		t.Fatalf("counted %d bytes of its own greetings", got)
	}
	for _, send := range []string{"request\n", helloLine + "request\n"} {
		before := pool.received.Load()
		_, reader := dialTestFront(t, socket, send)
		if data, err := io.ReadAll(reader); err != nil || !strings.HasSuffix(string(data), reply) {
			t.Fatalf("received %d bytes, %v", len(data), err)
		}
		if got := pool.received.Load() - before; got != uint64(len(reply)) {
			t.Fatalf("counted %d of %d bytes", got, len(reply))
		}
	}
}

func TestChannelPoolSkipsUnusableReadyChannels(t *testing.T) {
	t.Parallel()
	listener, _ := frontTestListener(t)
	pool := &channelPool{ctx: context.Background(), dial: dialUnix(listener.Addr().String()), fresh: shelf{ready: make(chan *forwardChannel, 1)}}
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
		pool.fresh.ready <- ready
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

func TestChannelPoolGrowsWithUse(t *testing.T) {
	t.Parallel()
	var open atomic.Int32
	dial := namedForward(t, "a")
	ctx, cancel := context.WithCancel(t.Context())
	var workers sync.WaitGroup
	// Cleanups run backwards, and a forward waits for its channels to close.
	t.Cleanup(func() { cancel(); workers.Wait() })
	pool := newChannelPool(ctx, ctx, &workers, func(ctx context.Context) (channelConn, error) {
		conn, err := dial(ctx)
		if err != nil {
			return nil, err
		}
		open.Add(1)
		return countedChannel{conn, &open}, nil
	}, fewChannels, manyChannels)
	eventually(t, func() bool { return open.Load() == 2*fewChannels })

	// Only the kind that ran out holds more.
	const grown = manyChannels + fewChannels
	eventually(t, func() bool {
		var taken []*forwardChannel
		for range manyChannels {
			// A busy Mac can refuse one.
			if channel, err := pool.take(false); err == nil {
				taken = append(taken, channel)
			}
		}
		for _, channel := range taken {
			_ = channel.Close()
		}
		return open.Load() == grown
	})
	time.Sleep(20 * time.Millisecond)
	if now := open.Load(); now != grown {
		t.Fatalf("%d channels ready, want %d", now, grown)
	}
}

// namedForward answers every line of a stream with the forward's name, until the stream ends.
func namedForward(t *testing.T, name string) dialFunc {
	t.Helper()
	listener, _ := frontTestListener(t)
	serveTestForward(t, listener, func(int) string { return "run\n" },
		func(_ int, _ bool, line string, conn *net.UnixConn, rest io.Reader) {
			reader := bufio.NewReader(rest)
			for err := error(nil); err == nil; line, err = reader.ReadString('\n') {
				_, _ = io.WriteString(conn, name+" "+line)
			}
		})
	return dialUnix(listener.Addr().String())
}

type countedChannel struct {
	channelConn
	open *atomic.Int32
}

func (c countedChannel) Close() error {
	c.open.Add(-1)
	return c.channelConn.Close()
}

func say(t *testing.T, app *net.UnixConn, reader *bufio.Reader, line, want string) {
	t.Helper()
	if _, err := io.WriteString(app, line+"\n"); err != nil {
		t.Fatal(err)
	}
	expectLine(t, reader, want+" "+line+"\n")
}

func TestFrontMovesNewStreamsToAnotherRoute(t *testing.T) {
	t.Parallel()
	var open atomic.Int32
	var ended atomic.Bool
	dialA := namedForward(t, "a")
	socket, front := runTestFront(t, func(int) string { return "run\n" }, func(int, bool, string, *net.UnixConn, io.Reader) {})
	front.use(&route{end: func() { ended.Store(true) }, dial: func(ctx context.Context) (channelConn, error) {
		conn, err := dialA(ctx)
		if err != nil {
			return nil, err
		}
		open.Add(1)
		return countedChannel{conn, &open}, nil
	}})
	next := namedForward(t, "b")
	// Cleanups run backwards, and a forward waits for the front to close its channels.
	t.Cleanup(front.stop)
	old, oldReader := dialTestFront(t, socket, "first\n")
	expectLine(t, oldReader, "a first\n")
	eventually(t, func() bool { return open.Load() > 2*fewChannels })

	front.use(testRoute(next))
	moved, movedReader := dialTestFront(t, socket, "second\n")
	expectLine(t, movedReader, "b second\n")
	say(t, moved, movedReader, "more", "b")
	// Only the open stream still holds a channel of the old route.
	eventually(t, func() bool { return open.Load() == 1 })
	say(t, old, oldReader, "still there", "a")
	if ended.Load() {
		t.Fatal("the old route ended under an open stream")
	}
	_ = old.Close()
	eventually(t, ended.Load)
	eventually(t, func() bool {
		front.mu.Lock()
		defer front.mu.Unlock()
		return len(front.routes) == 1
	})
}

func TestFrontStopEndsReplacedRoutes(t *testing.T) {
	t.Parallel()
	var ended atomic.Int32
	named := func(name string) *route {
		return &route{dial: namedForward(t, name), end: sync.OnceFunc(func() { ended.Add(1) })}
	}
	socket, front := runTestFront(t, func(int) string { return "run\n" }, func(int, bool, string, *net.UnixConn, io.Reader) {})
	a, b := named("a"), named("b")
	t.Cleanup(front.stop)
	front.use(a)
	_, reader := dialTestFront(t, socket, "first\n")
	expectLine(t, reader, "a first\n")
	front.use(b)
	front.stop()
	if _, err := reader.ReadByte(); err != io.EOF {
		t.Fatalf("stream on a replaced route after stop: %v", err)
	}
	if ended.Load() != 2 {
		t.Fatalf("%d routes ended, want 2", ended.Load())
	}
}

func TestFrontSwapsRoutesWhileStreamsOpen(t *testing.T) {
	t.Parallel()
	socket, front := runTestFront(t, func(int) string { return "run\n" }, func(int, bool, string, *net.UnixConn, io.Reader) {})
	dial := namedForward(t, "a")
	t.Cleanup(front.stop)
	front.use(testRoute(dial))
	var streams sync.WaitGroup
	defer streams.Wait()
	// More at once would overflow the listener's backlog.
	open := make(chan struct{}, 40)
	for i := range 200 {
		if i%40 == 20 {
			front.use(testRoute(dial))
		}
		open <- struct{}{}
		streams.Go(func() {
			defer func() { <-open }()
			conn, err := net.Dial("unix", socket)
			if err != nil {
				t.Error(err)
				return
			}
			defer conn.Close()
			_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
			_, _ = io.WriteString(conn, "request\n")
			if line, err := bufio.NewReader(conn).ReadString('\n'); line != "a request\n" {
				t.Errorf("stream %d received %q (%v)", i, line, err)
			}
		})
	}
}
