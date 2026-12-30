// Package network is both ends of a connection between two Macs without SSH.
package network

import (
	"context"
	"errors"
	"io"
	"net"
	"sync"
	"syscall"
	"time"

	"github.com/coder/websocket"
)

// closeLimit is how long a closing stream may wait for the other side.
const closeLimit = 10 * time.Second

// compression keeps its window between messages, as most screen updates are too small to shrink
// by themselves. It takes about 0.8 MB for each stream that sends more than keystrokes.
const compression = websocket.CompressionContextTakeover

type socket = net.Conn

// Conn is one WebSocket used like a Unix socket connection. An empty binary message means that
// the sender has no more input. Deadlines and addresses are those of the TCP socket, and a
// deadline that passes may end the whole stream.
type Conn struct {
	socket // the TCP socket below TLS
	ws     *websocket.Conn

	reading      sync.Mutex
	message      io.Reader // the message being read, or nil
	empty, ended bool

	closing sync.Once
}

func newConn(ws *websocket.Conn, raw net.Conn) *Conn {
	// A terminal snapshot can be 60 MB. Read streams it, so no message is held whole.
	ws.SetReadLimit(-1)
	return &Conn{socket: raw, ws: ws}
}

func (c *Conn) Read(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	c.reading.Lock()
	defer c.reading.Unlock()
	for !c.ended {
		if c.message == nil {
			kind, message, err := c.ws.Reader(context.Background())
			if status := websocket.CloseStatus(err); status == websocket.StatusNormalClosure || status == websocket.StatusGoingAway {
				c.ended = true
				break
			}
			if err != nil {
				return 0, err
			}
			if kind != websocket.MessageBinary {
				return 0, errors.New("network: text message on a stream")
			}
			c.message, c.empty = message, true
		}
		n, err := c.message.Read(p)
		c.empty = c.empty && n == 0
		if err == io.EOF {
			c.message, c.ended, err = nil, c.empty, nil
		}
		if n > 0 || err != nil {
			return n, err
		}
	}
	return 0, io.EOF
}

func (c *Conn) Write(p []byte) (int, error) {
	// An empty message would end the input.
	if len(p) == 0 {
		return 0, nil
	}
	if err := c.ws.Write(context.Background(), websocket.MessageBinary, p); err != nil {
		return 0, err
	}
	return len(p), nil
}

// Ping waits for the other side to answer. Only a stream that is being read hears the answer.
func (c *Conn) Ping(ctx context.Context) error { return c.ws.Ping(ctx) }

// CloseWrite ends this side's input. The other direction stays open.
func (c *Conn) CloseWrite() error {
	return c.ws.Write(context.Background(), websocket.MessageBinary, nil)
}

// Close returns at once and never waits on the network, so callers may hold locks. The other side
// can read everything written before it, also when its own input is still unread here.
func (c *Conn) Close() error {
	c.closing.Do(func() {
		// Also replaces a write deadline that has passed, which would stop the close frame.
		c.socket.SetDeadline(time.Now().Add(closeLimit))
		// A later deadline call would replace the one above, and the library itself puts no time
		// limit on skipping the rest of a half-received frame.
		time.AfterFunc(closeLimit, c.Abort)
		// Closing the socket with input unread would send a reset, which can destroy a reply
		// still on its way. The close handshake reads that input first.
		go c.ws.Close(websocket.StatusNormalClosure, "")
	})
	return nil
}

// Abort cuts the stream at once. Data still on its way may be lost.
func (c *Conn) Abort() {
	// Not ws.CloseNow, which only waits while a Close is running.
	c.socket.Close()
}

// Idle reports, without waiting, that the other side has neither closed the stream nor sent
// anything.
func (c *Conn) Idle() bool { return Idle(c.socket.(syscall.Conn)) }

// Idle is that question for a socket. A read deadline cannot answer it: one in the past times
// out before looking at the socket.
func Idle(socket syscall.Conn) bool {
	raw, err := socket.SyscallConn()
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
