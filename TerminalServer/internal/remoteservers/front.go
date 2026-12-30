package remoteservers

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"time"

	"ibudo-terminal-server/internal/network"
)

const (
	readyChannels = 8
	// A network connection costs about 4 KB and three round trips to open. A slow VPN relay
	// can take many seconds for a whole stock, so it grows with use.
	fewChannels, manyChannels = 2, 16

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

func (c unixChannel) Idle() bool { return network.Idle(c.UnixConn) }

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
	ctx            context.Context // bounds the dials
	stock          context.Context // ends the channels held ready
	dial           dialFunc
	fresh, greeted shelf
	received       atomic.Uint64 // bytes the app's streams got, for the health check
}

// shelf holds a few channels ready, and one more each time it runs out.
type shelf struct {
	ready  chan *forwardChannel
	wanted chan struct{} // each value lets one more be held
}

func newShelf(few, many int) shelf {
	s := shelf{make(chan *forwardChannel), make(chan struct{}, many)}
	for range few {
		s.wanted <- struct{}{}
	}
	return s
}

// countedReader hides the connection's other methods, so no copy can go around Read.
type countedReader struct {
	source io.Reader
	count  *atomic.Uint64
}

func (r *countedReader) Read(p []byte) (int, error) {
	n, err := r.source.Read(p)
	r.count.Add(uint64(n))
	return n, err
}

func newChannelPool(ctx, stock context.Context, workers *sync.WaitGroup, dial dialFunc, few, many int) *channelPool {
	pool := &channelPool{ctx: ctx, stock: stock, dial: dial, fresh: newShelf(few, many), greeted: newShelf(few, many)}
	for range many {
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
	counted := &countedReader{conn, &p.received}
	channel := &forwardChannel{channelConn: conn, reader: bufio.NewReader(counted)}
	if !greet {
		return channel, nil
	}
	// The reply to this "hello" shows that a new connection works, not that the open ones do.
	counted.count = new(atomic.Uint64)
	stop := context.AfterFunc(p.ctx, func() { _ = conn.Close() })
	defer stop()
	if _, err = io.WriteString(conn, helloLine); err == nil {
		channel.hello, err = channel.reader.ReadBytes('\n')
	}
	if err != nil {
		_ = conn.Close()
		return nil, err
	}
	counted.count = &p.received
	return channel, nil
}

// fill waits until its channel is wanted, then always holds one on offer.
func (p *channelPool) fill(shelf shelf, greet bool) {
	select {
	case <-shelf.wanted:
	case <-p.stock.Done():
	}
	for p.stock.Err() == nil {
		channel, err := p.open(greet)
		if err != nil {
			select {
			case <-p.stock.Done():
			case <-time.After(channelRetryDelay):
			}
			continue
		}
		select {
		case shelf.ready <- channel:
		case <-p.stock.Done():
			_ = channel.Close()
		}
	}
}

func (p *channelPool) take(greet bool) (*forwardChannel, error) {
	shelf := p.fresh
	if greet {
		shelf = p.greeted
	}
	for {
		select {
		case channel := <-shelf.ready:
			if channel.idle() {
				return channel, nil
			}
			_ = channel.Close()
		default:
			channel, err := p.open(greet)
			if err == nil {
				// Not before, or the two would share a slow link.
				select {
				case shelf.wanted <- struct{}{}:
				default:
				}
			}
			return channel, err
		}
	}
}

// route is one way to the other server, as a front uses it. It shares the app's streams
// between two forwards where it has two: large transfers go over the second while it is up, so
// typing does not queue behind them.
type route struct {
	dial   dialFunc
	end    func()       // cuts what carries the route; safe to call twice
	beside func(*route) // over SSH, runs the second forward while the route lasts
	// Over the network only: where to ask for a check, how long input may go unanswered before
	// it does, how long the sentinel may take once the route is replaced, the sentinel, and
	// whether that has answered the latest check.
	suspect  chan struct{}
	quiet    time.Duration
	slow     time.Duration
	sentinel atomic.Pointer[sentinel]
	answered atomic.Bool

	// The front sets the rest when it takes the route on.
	ctx     context.Context // ends when the route closes
	cancel  context.CancelFunc
	stock   context.Context // ends when another route takes over: nothing more is held ready
	retire  context.CancelFunc
	typing  *channelPool
	bulk    atomic.Pointer[channelPool] // nil while the second forward is down
	workers sync.WaitGroup
	streams sync.WaitGroup // the app's streams it carries
}

// doubt asks for a check of the link.
func (rt *route) doubt() {
	select {
	case rt.suspect <- struct{}{}:
	default:
	}
}

// cut ends a replaced route at once: its connections may never answer.
func (rt *route) cut() {
	// Ended first: cancelling closes politely what is still being opened, which can then no
	// longer be cut.
	rt.end()
	rt.cancel()
}

// sentinel is a connection that carries nothing and stands for every connection of its age.
type sentinel struct {
	linkConn
	ended context.Context // done once nothing more is read, so that no answer can come
}

// keepSentinel opens the sentinel and reads it, which is what hears its answers. It is never
// opened again: that the connections of its age died is what a check has to see.
func (rt *route) keepSentinel() {
	for rt.ctx.Err() == nil {
		conn, err := rt.dial(rt.ctx)
		if err != nil {
			select {
			case <-rt.ctx.Done():
			case <-time.After(channelRetryDelay):
			}
			continue
		}
		ended, end := context.WithCancel(context.Background())
		opened := &sentinel{conn.(linkConn), ended}
		rt.sentinel.Store(opened)
		stop := context.AfterFunc(rt.ctx, opened.Abort)
		defer stop()
		_, _ = io.Copy(io.Discard, opened)
		end()
		opened.Abort()
		if rt.ctx.Err() == nil {
			rt.doubt()
		}
		return
	}
}

// ping asks the sentinel for a sign of life, and says how that failed. Without a sentinel yet
// there is nothing to ask, which fails no check but is no answer either.
func (rt *route) ping(ctx context.Context) string {
	open := rt.sentinel.Load()
	if open == nil {
		return ""
	}
	// The library keeps a ping waiting after its connection has ended.
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	defer context.AfterFunc(open.ended, cancel)()
	switch err := open.Ping(ctx); {
	case err == nil:
		rt.answered.Store(true)
		return ""
	case ctx.Err() != nil && open.ended.Err() == nil:
		return remoteProbeTimedOut
	}
	return remoteProbeUnavailable
}

// ask cuts a replaced route that no longer answers, as the checks of the link do not cover it.
func (rt *route) ask() {
	before := rt.typing.received.Load()
	ctx, cancel := context.WithTimeout(rt.ctx, rt.slow)
	defer cancel()
	if rt.ping(ctx) != "" {
		// A sentinel that has ended says so at once, while its route may still be delivering.
		<-ctx.Done()
		if rt.typing.received.Load() == before {
			rt.cut()
		}
	}
}

// tap calls seen whenever bytes pass.
type tap struct {
	source io.Reader
	seen   func()
}

func (t tap) Read(p []byte) (int, error) {
	n, err := t.source.Read(p)
	if n > 0 {
		t.seen()
	}
	return n, err
}

// watch asks for a check when input to a terminal gets nothing back at all. No answer may be
// right, as at a password prompt, and then it costs one check.
func (rt *route) watch(input, output io.Reader) (io.Reader, io.Reader, func() bool) {
	var waiting atomic.Bool
	late := time.AfterFunc(rt.quiet, func() {
		if waiting.CompareAndSwap(true, false) {
			rt.doubt()
		}
	})
	sent := func() {
		// Not on every input, or steady typing would push the limit away for ever.
		if waiting.CompareAndSwap(false, true) {
			late.Reset(rt.quiet)
		}
	}
	return tap{input, sent}, tap{output, func() { waiting.Store(false) }}, late.Stop
}

func (rt *route) start(parent context.Context) {
	rt.ctx, rt.cancel = context.WithCancel(parent)
	rt.stock, rt.retire = context.WithCancel(rt.ctx)
	few, many := readyChannels, readyChannels
	if rt.beside == nil {
		few, many = fewChannels, manyChannels
	}
	rt.typing = newChannelPool(rt.ctx, rt.stock, &rt.workers, rt.dial, few, many)
	if rt.suspect != nil {
		rt.workers.Go(rt.keepSentinel)
	}
	if rt.beside != nil {
		rt.workers.Go(func() { rt.beside(rt) })
	}
}

func (rt *route) close() {
	rt.cancel()
	rt.workers.Wait()
	rt.end()
}

// useBulk sends large transfers over the second forward, which dial reaches, until it exits
// or the route closes.
func (rt *route) useBulk(dial dialFunc, exited <-chan struct{}) {
	ctx, cancel := context.WithCancel(rt.ctx)
	var workers sync.WaitGroup
	rt.bulk.Store(newChannelPool(ctx, ctx, &workers, dial, readyChannels, readyChannels))
	select {
	case <-exited:
	case <-ctx.Done():
	}
	rt.bulk.Store(nil)
	cancel()
	workers.Wait()
}

func (rt *route) take(bulk bool) (*forwardChannel, error) {
	if pool := rt.bulk.Load(); bulk && pool != nil {
		if channel, err := pool.take(false); err == nil {
			return channel, nil
		}
	}
	return rt.typing.take(false)
}

// greet answers the app's "hello" and reads its next line, which decides the forward.
func (rt *route) greet(app *net.UnixConn, reader *bufio.Reader) (*forwardChannel, []byte, error) {
	channel, err := rt.typing.take(true)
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
	if pool := rt.bulk.Load(); pool != nil {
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

// front serves the app's socket over the route in use. A replaced route lasts until its
// streams have ended.
type front struct {
	listener net.Listener
	ctx      context.Context
	cancel   context.CancelFunc
	workers  sync.WaitGroup
	mu       sync.Mutex
	current  *route
	routes   map[*route]bool // every route not closed yet
}

func startFront(socket string, first *route) (*front, error) {
	listener, err := net.Listen("unix", socket)
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(socket, 0600); err != nil {
		_ = listener.Close()
		return nil, err
	}
	ctx, cancel := context.WithCancel(context.Background())
	f := &front{listener: listener, ctx: ctx, cancel: cancel, routes: make(map[*route]bool)}
	f.use(first)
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

// use carries new streams over next. Open ones stay where they are. Only the front's owner may
// call it, and not once it has stopped the front.
func (f *front) use(next *route) {
	next.start(f.ctx)
	f.mu.Lock()
	old := f.current
	f.current, f.routes[next] = next, true
	f.mu.Unlock()
	if old == nil {
		return
	}
	old.retire()
	f.workers.Go(func() {
		old.streams.Wait()
		old.close()
		f.mu.Lock()
		defer f.mu.Unlock()
		delete(f.routes, old)
	})
}

// askReplaced has each replaced route answer for itself.
func (f *front) askReplaced() {
	f.mu.Lock()
	defer f.mu.Unlock()
	for rt := range f.routes {
		if rt != f.current {
			f.workers.Go(rt.ask)
		}
	}
}

func (f *front) acquire() *route {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.current.streams.Add(1)
	return f.current
}

func (f *front) stop() {
	// Cut first, as closing a stream politely can hold a pending read for seconds.
	f.mu.Lock()
	for rt := range f.routes {
		rt.end()
	}
	current := f.current
	f.mu.Unlock()
	f.cancel()
	_ = f.listener.Close()
	f.workers.Wait()
	current.close()
}

// serve carries one stream of the app over a channel chosen by what it asks for.
func (f *front) serve(app *net.UnixConn) {
	defer app.Close()
	stopApp := context.AfterFunc(f.ctx, func() { _ = app.Close() })
	defer stopApp()
	reader := bufio.NewReader(app)
	line, _ := reader.ReadBytes('\n')
	if len(line) == 0 {
		return
	}
	// This route carries the whole stream, also when another takes over meanwhile.
	rt := f.acquire()
	defer rt.streams.Done()
	stopRoute := context.AfterFunc(rt.ctx, func() { _ = app.Close() })
	defer stopRoute()
	var channel *forwardChannel
	var err error
	if op, bulk := classifyRequest(line); op == "hello" {
		channel, line, err = rt.greet(app, reader)
	} else {
		channel, err = rt.take(bulk)
	}
	if err != nil {
		return
	}
	defer channel.Close()
	stopChannel := context.AfterFunc(f.ctx, func() { _ = channel.Close() })
	defer stopChannel()
	input := io.MultiReader(bytes.NewReader(line), reader)
	var output io.Reader = channel.reader
	if op, _ := classifyRequest(line); op == "attach" && rt.suspect != nil {
		var stopWatch func() bool
		input, output, stopWatch = rt.watch(input, output)
		defer stopWatch()
	}
	// Each direction ends on its own: relay streams half-close and still expect the rest.
	var upload sync.WaitGroup
	upload.Go(func() {
		_, _ = io.Copy(channel, input)
		_ = channel.CloseWrite()
	})
	if _, err := io.Copy(app, output); err != nil {
		// The app may send its last request and close at once. The other server still has
		// to receive it, and may read no further until its own output is taken. This ends
		// with the upload, when the channel closes: the other server may never stop sending.
		go func() { _, _ = io.Copy(io.Discard, channel.reader) }()
	}
	_ = app.CloseWrite()
	upload.Wait()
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
