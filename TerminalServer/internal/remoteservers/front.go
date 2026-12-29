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
	"syscall"
	"time"
)

const (
	readyChannels     = 8
	channelRetryDelay = time.Second
	helloLine         = `{"op":"hello"}` + "\n"
)

type forwardChannel struct {
	*net.UnixConn
	reader *bufio.Reader
	hello  []byte // the reply this channel received, on greeted channels
}

// idle reports, without waiting, that the other server has neither closed the
// channel nor sent anything. A read deadline cannot tell: one in the past times
// out before looking at the socket.
func (c *forwardChannel) idle() bool {
	raw, err := c.SyscallConn()
	if err != nil {
		return false
	}
	var peek error
	err = raw.Read(func(fd uintptr) bool {
		_, _, peek = syscall.Recvfrom(int(fd), make([]byte, 1), syscall.MSG_PEEK|syscall.MSG_DONTWAIT)
		return true
	})
	return err == nil && errors.Is(peek, syscall.EAGAIN) && c.reader.Buffered() == 0
}

// channelPool opens channels ahead of time, so a stream does not wait a round trip
// for one. It keeps two kinds because the other server refuses "service" after a
// "hello", while a stream that starts with "hello" can save that round trip too.
type channelPool struct {
	ctx            context.Context
	socket         string
	fresh, greeted chan *forwardChannel
}

func newChannelPool(ctx context.Context, workers *sync.WaitGroup, socket string) *channelPool {
	pool := &channelPool{ctx, socket, make(chan *forwardChannel), make(chan *forwardChannel)}
	for range readyChannels {
		workers.Go(func() { pool.fill(pool.fresh, false) })
		workers.Go(func() { pool.fill(pool.greeted, true) })
	}
	return pool
}

func (p *channelPool) open(greet bool) (*forwardChannel, error) {
	conn, err := (&net.Dialer{}).DialContext(p.ctx, "unix", p.socket)
	if err != nil {
		return nil, err
	}
	channel := &forwardChannel{UnixConn: conn.(*net.UnixConn), reader: bufio.NewReader(conn)}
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

// startFront serves socket from channels on the ssh forward at sshSocket. The
// returned stop ends every stream and channel and waits for them.
func startFront(socket, sshSocket string) (func(), error) {
	listener, err := net.Listen("unix", socket)
	if err != nil {
		return nil, err
	}
	if err := os.Chmod(socket, 0600); err != nil {
		_ = listener.Close()
		return nil, err
	}
	ctx, cancel := context.WithCancel(context.Background())
	workers := &sync.WaitGroup{}
	pool := newChannelPool(ctx, workers, sshSocket)
	workers.Go(func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			workers.Go(func() { pool.serve(conn.(*net.UnixConn)) })
		}
	})
	return func() {
		cancel()
		_ = listener.Close()
		workers.Wait()
	}, nil
}

// serve carries one stream of the app over a channel chosen by its first line.
func (p *channelPool) serve(app *net.UnixConn) {
	defer app.Close()
	stopApp := context.AfterFunc(p.ctx, func() { _ = app.Close() })
	defer stopApp()
	reader := bufio.NewReader(app)
	line, _ := reader.ReadBytes('\n')
	if len(line) == 0 {
		return
	}
	var first struct{ Op string }
	greet := json.Unmarshal(line, &first) == nil && first.Op == "hello"
	channel, err := p.take(greet)
	if err != nil {
		return
	}
	defer channel.Close()
	stopChannel := context.AfterFunc(p.ctx, func() { _ = channel.Close() })
	defer stopChannel()
	input := io.Reader(reader)
	if greet {
		// The app checks which server run it reached, so it must see this channel's reply.
		_, _ = app.Write(channel.hello)
	} else {
		input = io.MultiReader(bytes.NewReader(line), reader)
	}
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
