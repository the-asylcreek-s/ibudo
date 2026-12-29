package remoteservers

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const (
	readyChannels     = 8
	channelRetryDelay = time.Second
	helloLine         = `{"op":"hello"}` + "\n"
)

// channelConn is one connection to the other server, however it gets there.
type channelConn interface {
	net.Conn
	CloseWrite() error
	// Idle reports, without waiting, that the other server has neither closed the
	// connection nor sent anything.
	Idle() bool
}

type dialFunc func(context.Context) (channelConn, error)

type unixChannel struct{ *net.UnixConn }

// A read deadline cannot answer this: one in the past times out before looking at the socket.
func (c unixChannel) Idle() bool {
	raw, err := c.SyscallConn()
	if err != nil {
		return false
	}
	var peek error
	err = raw.Read(func(fd uintptr) bool {
		_, _, peek = syscall.Recvfrom(int(fd), make([]byte, 1), syscall.MSG_PEEK|syscall.MSG_DONTWAIT)
		return true
	})
	return err == nil && errors.Is(peek, syscall.EAGAIN)
}

func dialUnix(socket string) dialFunc {
	return func(ctx context.Context) (channelConn, error) {
		conn, err := (&net.Dialer{}).DialContext(ctx, "unix", socket)
		if err != nil {
			return nil, err
		}
		return unixChannel{conn.(*net.UnixConn)}, nil
	}
}

type forwardChannel struct {
	channelConn
	reader *bufio.Reader
	hello  []byte // the reply this channel received, on greeted channels
}

func (c *forwardChannel) idle() bool { return c.Idle() && c.reader.Buffered() == 0 }

// channelPool opens channels ahead of time, so a stream does not wait a round trip
// for one. It keeps two kinds because the other server refuses "service" after a
// "hello", while a stream that starts with "hello" can save that round trip too.
type channelPool struct {
	ctx            context.Context
	dial           dialFunc
	fresh, greeted chan *forwardChannel
	received       atomic.Uint64 // bytes from the other server, for the health check
}

// countedReader hides the connection's other methods, so no copy can go around Read.
type countedReader struct {
	source io.Reader
	count  *atomic.Uint64
}

func (r countedReader) Read(p []byte) (int, error) {
	n, err := r.source.Read(p)
	r.count.Add(uint64(n))
	return n, err
}

func newChannelPool(ctx context.Context, workers *sync.WaitGroup, dial dialFunc) *channelPool {
	pool := &channelPool{ctx: ctx, dial: dial, fresh: make(chan *forwardChannel), greeted: make(chan *forwardChannel)}
	for range readyChannels {
		workers.Go(func() { pool.fill(pool.fresh, false) })
		workers.Go(func() { pool.fill(pool.greeted, true) })
	}
	return pool
}

func (p *channelPool) open(greet bool) (*forwardChannel, error) {
	conn, err := p.dial(p.ctx)
	if err != nil {
		return nil, err
	}
	channel := &forwardChannel{channelConn: conn, reader: bufio.NewReader(countedReader{conn, &p.received})}
	if !greet {
		return channel, nil
	}
	stop := context.AfterFunc(p.ctx, func() { _ = conn.Close() })
	defer stop()
	if _, err = io.WriteString(conn, helloLine); err == nil {
		channel.hello, err = channel.reader.ReadBytes('\n')
	}
	if err != nil {
		_ = conn.Close()
		return nil, err
	}
	return channel, nil
}

// fill holds one channel on offer until it is taken.
func (p *channelPool) fill(ready chan<- *forwardChannel, greet bool) {
	for p.ctx.Err() == nil {
		channel, err := p.open(greet)
		if err != nil {
			select {
			case <-p.ctx.Done():
			case <-time.After(channelRetryDelay):
			}
			continue
		}
		select {
		case ready <- channel:
		case <-p.ctx.Done():
			_ = channel.Close()
		}
	}
}

func (p *channelPool) take(greet bool) (*forwardChannel, error) {
	ready := p.fresh
	if greet {
		ready = p.greeted
	}
	for {
		select {
		case channel := <-ready:
			if channel.idle() {
				return channel, nil
			}
			_ = channel.Close()
		default:
			return p.open(greet)
		}
	}
}

// front shares the app's streams between two ssh forwards: large transfers go
// over the second while it is up, so typing does not queue behind them.
type front struct {
	typing   *channelPool
	bulk     atomic.Pointer[channelPool] // nil while the second forward is down
	listener net.Listener
	cancel   context.CancelFunc
	workers  sync.WaitGroup
}

// startFront serves socket from channels that dial opens to the other server.
func startFront(socket string, dial dialFunc) (*front, error) {
	listener, err := net.Listen("unix", socket)
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(socket, 0600); err != nil {
		_ = listener.Close()
		return nil, err
	}
	ctx, cancel := context.WithCancel(context.Background())
	f := &front{listener: listener, cancel: cancel}
	f.typing = newChannelPool(ctx, &f.workers, dial)
	f.workers.Go(func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			f.workers.Go(func() { f.serve(conn.(*net.UnixConn)) })
		}
	})
	return f, nil
}

func (f *front) stop() {
	f.cancel()
	_ = f.listener.Close()
	f.workers.Wait()
}

// useBulk sends large transfers over the second ssh forward, which dial reaches,
// until its ssh exits or the front stops.
func (f *front) useBulk(dial dialFunc, exited <-chan struct{}) {
	ctx, cancel := context.WithCancel(f.typing.ctx)
	var workers sync.WaitGroup
	f.bulk.Store(newChannelPool(ctx, &workers, dial))
	select {
	case <-exited:
	case <-ctx.Done():
	}
	f.bulk.Store(nil)
	cancel()
	workers.Wait()
}

// serve carries one stream of the app over a channel chosen by what it asks for.
func (f *front) serve(app *net.UnixConn) {
	defer app.Close()
	ctx := f.typing.ctx
	stopApp := context.AfterFunc(ctx, func() { _ = app.Close() })
	defer stopApp()
	reader := bufio.NewReader(app)
	line, _ := reader.ReadBytes('\n')
	if len(line) == 0 {
		return
	}
	var channel *forwardChannel
	var err error
	if op, bulk := classifyRequest(line); op == "hello" {
		channel, line, err = f.greet(app, reader)
	} else {
		channel, err = f.take(bulk)
	}
	if err != nil {
		return
	}
	defer channel.Close()
	stopChannel := context.AfterFunc(ctx, func() { _ = channel.Close() })
	defer stopChannel()
	input := io.MultiReader(bytes.NewReader(line), reader)
	// Each direction ends on its own: relay streams half-close and still expect the rest.
	var upload sync.WaitGroup
	upload.Go(func() {
		_, _ = io.Copy(channel, input)
		_ = channel.CloseWrite()
	})
	if _, err := io.Copy(app, channel.reader); err != nil {
		// The app may send its last request and close at once. The other server still has
		// to receive it, and may read no further until its own output is taken. This ends
		// with the upload, when the channel closes: the other server may never stop sending.
		go func() { _, _ = io.Copy(io.Discard, channel.reader) }()
	}
	_ = app.CloseWrite()
	upload.Wait()
}

func (f *front) take(bulk bool) (*forwardChannel, error) {
	if pool := f.bulk.Load(); bulk && pool != nil {
		if channel, err := pool.take(false); err == nil {
			return channel, nil
		}
	}
	return f.typing.take(false)
}

// greet answers the app's "hello" and reads its next line, which decides the forward.
func (f *front) greet(app *net.UnixConn, reader *bufio.Reader) (*forwardChannel, []byte, error) {
	channel, err := f.typing.take(true)
	if err != nil {
		return nil, nil, err
	}
	// The app checks which server run it reached, so it must see this channel's reply.
	_, _ = app.Write(channel.hello)
	line, err := reader.ReadBytes('\n')
	if len(line) == 0 {
		_ = channel.Close()
		return nil, nil, err
	}
	if pool := f.bulk.Load(); pool != nil {
		if op, _ := classifyRequest(line); op == "relay" {
			if moved, err := pool.take(true); err == nil {
				// The app has already been told which server run it reached.
				if bytes.Equal(moved.hello, channel.hello) {
					_ = channel.Close()
					return moved, line, nil
				}
				_ = moved.Close()
			}
		}
	}
	return channel, line, nil
}

// classifyRequest reports a request's op and whether it can carry a large transfer.
func classifyRequest(line []byte) (string, bool) {
	var request struct {
		Op      string
		Service struct{ Method string }
	}
	if json.Unmarshal(line, &request) != nil {
		return "", false
	}
	method := request.Service.Method
	return request.Op, request.Op == "relay" ||
		request.Op == "service" && method != "changes.wait" && method != "server.info"
}
