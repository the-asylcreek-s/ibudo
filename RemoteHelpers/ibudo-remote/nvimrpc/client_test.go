package nvimrpc

import (
	"bufio"
	"context"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// shortDir returns a private directory under /tmp (unix socket paths are limited to ~104 bytes).
func shortDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "ibd-736-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	return dir
}

// fakeServer is a unix listener whose accepted connections are handled by serve.
type fakeServer struct {
	path     string
	listener net.Listener
	conns    chan net.Conn
}

func startFake(t *testing.T, dir string) *fakeServer {
	t.Helper()
	path := filepath.Join(dir, "s")
	l, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	f := &fakeServer{path: path, listener: l, conns: make(chan net.Conn, 4)}
	t.Cleanup(func() { l.Close() })
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			f.conns <- c
		}
	}()
	return f
}

func (f *fakeServer) accept(t *testing.T) (net.Conn, *decoder) {
	t.Helper()
	select {
	case c := <-f.conns:
		t.Cleanup(func() { c.Close() })
		return c, &decoder{r: bufio.NewReader(c)}
	case <-time.After(5 * time.Second):
		t.Fatal("no connection")
		return nil, nil
	}
}

func send(t *testing.T, c net.Conn, message ...any) {
	t.Helper()
	data, err := encode(nil, message, 0)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := c.Write(data); err != nil {
		t.Fatal(err)
	}
}

func readRequest(t *testing.T, d *decoder) (id any, method string, args []any) {
	t.Helper()
	value, err := d.next()
	if err != nil {
		t.Fatal(err)
	}
	m := value.([]any)
	return m[1], m[2].(string), m[3].([]any)
}

func ctxFor(d time.Duration) (context.Context, context.CancelFunc) {
	return context.WithTimeout(context.Background(), d)
}

func TestCallPairsReply(t *testing.T) {
	t.Parallel()
	f := startFake(t, shortDir(t))
	c, err := Dial(f.path, os.Getpid(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	server, d := f.accept(t)
	go func() {
		id, method, args := readRequest(t, d)
		send(t, server, 1, id, nil, []any{method, args[0]})
	}()
	ctx, cancel := ctxFor(2 * time.Second)
	defer cancel()
	got, err := c.Call(ctx, "echo", "x")
	if err != nil {
		t.Fatal(err)
	}
	if pair := got.([]any); pair[0] != "echo" || pair[1] != "x" {
		t.Fatalf("result %#v", got)
	}
}

func TestCallErrorReply(t *testing.T) {
	t.Parallel()
	f := startFake(t, shortDir(t))
	c, err := Dial(f.path, os.Getpid(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	server, d := f.accept(t)
	go func() {
		id, _, _ := readRequest(t, d)
		send(t, server, 1, id, []any{0, "boom"}, nil)
	}()
	ctx, cancel := ctxFor(2 * time.Second)
	defer cancel()
	if _, err := c.Call(ctx, "x"); err == nil || !strings.Contains(err.Error(), "boom") {
		t.Fatalf("error %v", err)
	}
}

func TestTimeoutThenNextCallWorksAndLateReplyIsDiscarded(t *testing.T) {
	t.Parallel()
	f := startFake(t, shortDir(t))
	c, err := Dial(f.path, os.Getpid(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	server, d := f.accept(t)
	first, _ := ctxFor(30 * time.Millisecond)
	if _, err := c.Call(first, "slow"); err == nil {
		t.Fatal("expected a deadline error")
	}
	abandoned, _, _ := readRequest(t, d)
	go func() {
		send(t, server, 1, abandoned, nil, "late") // reply to the abandoned call arrives first
		id, _, _ := readRequest(t, d)
		send(t, server, 1, id, nil, "fresh")
	}()
	ctx, cancel := ctxFor(2 * time.Second)
	defer cancel()
	got, err := c.Call(ctx, "next")
	if err != nil || got != "fresh" {
		t.Fatalf("got %#v, %v", got, err)
	}
}

func TestServerCloseClosesDone(t *testing.T) {
	t.Parallel()
	f := startFake(t, shortDir(t))
	c, err := Dial(f.path, os.Getpid(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	server, _ := f.accept(t)
	server.Close()
	select {
	case <-c.Done():
	case <-time.After(5 * time.Second):
		t.Fatal("Done not closed")
	}
	ctx, cancel := ctxFor(time.Second)
	defer cancel()
	if _, err := c.Call(ctx, "x"); err == nil {
		t.Fatal("call on a closed client succeeded")
	}
}

func TestDialRefusesWrongPeerPID(t *testing.T) {
	t.Parallel()
	f := startFake(t, shortDir(t))
	if c, err := Dial(f.path, os.Getpid()+1, time.Second); err == nil {
		c.Close()
		t.Fatal("accepted a socket owned by a different pid")
	}
	if c, err := Dial(f.path, 0, time.Second); err == nil {
		c.Close()
		t.Fatal("accepted a missing pid")
	}
}

func TestDialRefusesWritableParent(t *testing.T) {
	t.Parallel()
	dir := shortDir(t)
	open := filepath.Join(dir, "open")
	if err := os.Mkdir(open, 0o700); err != nil {
		t.Fatal(err)
	}
	f := startFake(t, open)
	if err := os.Chmod(open, 0o777); err != nil {
		t.Fatal(err)
	}
	if c, err := Dial(f.path, os.Getpid(), time.Second); err == nil {
		c.Close()
		t.Fatal("accepted a world-writable parent")
	}
	if err := os.Chmod(open, 0o770); err != nil {
		t.Fatal(err)
	}
	if c, err := Dial(f.path, os.Getpid(), time.Second); err == nil {
		c.Close()
		t.Fatal("accepted a group-writable parent")
	}
	if err := os.Chmod(open, 0o700); err != nil {
		t.Fatal(err)
	}
	c, err := Dial(f.path, os.Getpid(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	c.Close()
}

func TestIncomingRequests(t *testing.T) {
	t.Parallel()
	f := startFake(t, shortDir(t))
	c, err := Dial(f.path, os.Getpid(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	server, d := f.accept(t)

	send(t, server, 0, 7, "ping", []any{})
	value, err := d.next()
	reply := value.([]any)
	if err != nil || reply[1] != int64(7) || reply[2] == nil {
		t.Fatalf("nil handler must answer with an error, got %#v (%v)", value, err)
	}
	if !strings.Contains(reply[2].([]any)[1].(string), "unsupported_method") {
		t.Fatalf("error %#v", reply[2])
	}

	c.SetOnRequest(func(method string, args []any) (any, error) { return method + "!", nil })
	send(t, server, 0, 8, "ping", []any{})
	value, err = d.next()
	reply = value.([]any)
	if err != nil || reply[1] != int64(8) || reply[2] != nil || reply[3] != "ping!" {
		t.Fatalf("handler reply %#v (%v)", value, err)
	}

	send(t, server, 2, "notify", []any{}) // notifications are ignored and do not break the stream
	go func() {
		id, _, _ := readRequest(t, d)
		send(t, server, 1, id, nil, true)
	}()
	ctx, cancel := ctxFor(2 * time.Second)
	defer cancel()
	if got, err := c.Call(ctx, "after"); err != nil || got != true {
		t.Fatalf("got %#v, %v", got, err)
	}
}

func TestMalformedMessageClosesClient(t *testing.T) {
	t.Parallel()
	f := startFake(t, shortDir(t))
	c, err := Dial(f.path, os.Getpid(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	server, _ := f.accept(t)
	if _, err := server.Write([]byte{0xc1}); err != nil {
		t.Fatal(err)
	}
	select {
	case <-c.Done():
	case <-time.After(5 * time.Second):
		t.Fatal("Done not closed")
	}
}

func TestRealNeovim(t *testing.T) {
	t.Parallel()
	nvim, err := exec.LookPath("nvim")
	if err != nil {
		t.Skip("nvim unavailable")
	}
	dir := shortDir(t)
	for _, name := range []string{"home", "config", "data", "state", "cache", "tmp"} {
		if err := os.Mkdir(filepath.Join(dir, name), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	socket := filepath.Join(dir, "s")
	cmd := exec.Command(nvim, "--clean", "--headless", "--listen", socket)
	cmd.Env = append(os.Environ(), "HOME="+dir+"/home", "XDG_CONFIG_HOME="+dir+"/config", "XDG_DATA_HOME="+dir+"/data",
		"XDG_STATE_HOME="+dir+"/state", "XDG_CACHE_HOME="+dir+"/cache", "TMPDIR="+dir+"/tmp")
	stdin, _ := cmd.StdinPipe()
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { stdin.Close(); cmd.Process.Kill(); cmd.Wait() })

	var c *Client
	deadline := time.Now().Add(5 * time.Second)
	for {
		if c, err = Dial(socket, cmd.Process.Pid, time.Second); err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal(err)
		}
		time.Sleep(5 * time.Millisecond)
	}
	defer c.Close()
	if id, err := c.ChannelID(); err != nil || id <= 0 {
		t.Fatalf("channel id %d (%v)", id, err)
	}
	ctx, cancel := ctxFor(2 * time.Second)
	defer cancel()
	got, err := c.Call(ctx, "nvim_exec_lua", "return vim.fn.getpid()", []any{})
	if err != nil || got != int64(cmd.Process.Pid) {
		t.Fatalf("getpid %#v (%v), want %d", got, err, cmd.Process.Pid)
	}
	if _, err := c.Call(ctx, "nvim_exec_lua", "error('bad')", []any{}); err == nil {
		t.Fatal("lua error not reported")
	}
	cmd.Process.Kill()
	select {
	case <-c.Done():
	case <-time.After(5 * time.Second):
		t.Fatal("Done not closed after nvim died")
	}
}

func TestNotificationsReachTheHandlerInOrderAndDoNotDisturbCalls(t *testing.T) {
	t.Parallel()
	f := startFake(t, shortDir(t))
	c, err := Dial(f.path, os.Getpid(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	got := make(chan string, 4)
	c.SetOnNotification(func(method string, args []any) { got <- method + ":" + args[0].(string) })
	server, d := f.accept(t)
	send(t, server, 2, "first", []any{"a"})
	send(t, server, 2, "second", []any{"b"})
	go func() {
		id, _, _ := readRequest(t, d)
		send(t, server, 2, "third", []any{"c"}) // a notification between request and reply
		send(t, server, 1, id, nil, "ok")
	}()
	ctx, cancel := ctxFor(2 * time.Second)
	defer cancel()
	if result, err := c.Call(ctx, "x"); err != nil || result != "ok" {
		t.Fatalf("call: %v, %v", result, err)
	}
	for _, want := range []string{"first:a", "second:b", "third:c"} {
		select {
		case have := <-got:
			if have != want {
				t.Fatalf("got %q, want %q", have, want)
			}
		case <-time.After(5 * time.Second):
			t.Fatalf("no notification %q", want)
		}
	}
}

func TestNotificationsWithoutHandlerAreDropped(t *testing.T) {
	t.Parallel()
	f := startFake(t, shortDir(t))
	c, err := Dial(f.path, os.Getpid(), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	server, d := f.accept(t)
	send(t, server, 2, "ignored", []any{"a"})
	go func() {
		id, _, _ := readRequest(t, d)
		send(t, server, 1, id, nil, "ok")
	}()
	ctx, cancel := ctxFor(2 * time.Second)
	defer cancel()
	if result, err := c.Call(ctx, "x"); err != nil || result != "ok" {
		t.Fatalf("call: %v, %v", result, err)
	}
}
