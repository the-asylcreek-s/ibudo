package nvimrpc

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

const (
	responseWriteTimeout = 2 * time.Second
	channelIDTimeout     = 2 * time.Second
)

// Client is one msgpack-RPC connection to a Neovim --listen socket. Calls are serialized: only
// one request is ever in flight.
type Client struct {
	conn net.Conn

	callMu  sync.Mutex // one Call at a time
	writeMu sync.Mutex // one writer at a time (Call and replies to Neovim's own requests)
	nextID  uint32

	mu             sync.Mutex
	waitID         uint32
	waiter         chan reply // nil when no Call is waiting; replies for other ids are discarded
	onRequest      func(method string, args []any) (any, error)
	onNotification func(method string, args []any)
	err            error

	done      chan struct{}
	closeOnce sync.Once
}

type reply struct {
	result any
	err    error
}

// Dial connects to path after checking that nothing untrusted can swap the socket, and requires
// the listening process to be wantPID.
func Dial(path string, wantPID int, timeout time.Duration) (*Client, error) {
	if wantPID <= 0 {
		return nil, errors.New("nvimrpc: process id required")
	}
	if err := CheckParents(path); err != nil {
		return nil, err
	}
	conn, err := net.DialTimeout("unix", path, timeout)
	if err != nil {
		return nil, err
	}
	unix, ok := conn.(*net.UnixConn)
	if !ok {
		conn.Close()
		return nil, errors.New("nvimrpc: not a unix connection")
	}
	pid, err := peerPID(unix)
	if err != nil {
		conn.Close()
		return nil, fmt.Errorf("nvimrpc: peer pid: %w", err)
	}
	if pid != wantPID {
		conn.Close()
		return nil, fmt.Errorf("nvimrpc: socket belongs to process %d, want %d", pid, wantPID)
	}
	c := &Client{conn: conn, done: make(chan struct{})}
	go c.read(&decoder{r: bufio.NewReader(conn)})
	return c, nil
}

// CheckParents walks every directory above path (symlinks resolved) up to "/" and refuses any
// that another user could write to: not owned by this user or root, or group/world-writable
// without the sticky bit.
func CheckParents(path string) error {
	dir, err := filepath.EvalSymlinks(filepath.Dir(path))
	if err != nil {
		return err
	}
	for {
		info, err := os.Lstat(dir)
		if err != nil {
			return err
		}
		st, ok := info.Sys().(*syscall.Stat_t)
		if !ok {
			return errors.New("nvimrpc: cannot read directory owner")
		}
		if st.Uid != uint32(os.Geteuid()) && st.Uid != 0 {
			return fmt.Errorf("nvimrpc: %s is owned by uid %d", dir, st.Uid)
		}
		if info.Mode().Perm()&0o022 != 0 && info.Mode()&os.ModeSticky == 0 {
			return fmt.Errorf("nvimrpc: %s is writable by others", dir)
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return nil
		}
		dir = parent
	}
}

// SetOnRequest sets the handler for requests Neovim sends us. Without one they get an
// "unsupported_method" error reply.
func (c *Client) SetOnRequest(handler func(method string, args []any) (any, error)) {
	c.mu.Lock()
	c.onRequest = handler
	c.mu.Unlock()
}

// SetOnNotification sets the handler for notifications Neovim sends us (rpcnotify). It runs on
// the reader goroutine, in order, so it must not block or call this client. Without one they are
// dropped.
func (c *Client) SetOnNotification(handler func(method string, args []any)) {
	c.mu.Lock()
	c.onNotification = handler
	c.mu.Unlock()
}

// Done is closed once the connection is gone.
func (c *Client) Done() <-chan struct{} { return c.done }

// Close closes the connection.
func (c *Client) Close() { c.shutdown(net.ErrClosed) }

func (c *Client) shutdown(err error) {
	c.closeOnce.Do(func() {
		c.mu.Lock()
		c.err = err
		c.mu.Unlock()
		c.conn.Close()
		close(c.done)
	})
}

func (c *Client) closedErr() error {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.err
}

// Call sends one request and waits for its reply. ctx's deadline bounds both the write and the
// wait. A timed-out Call is never retried; its late reply is discarded.
func (c *Client) Call(ctx context.Context, method string, args ...any) (any, error) {
	c.callMu.Lock()
	defer c.callMu.Unlock()
	select {
	case <-c.done:
		return nil, c.closedErr()
	default:
	}
	if args == nil {
		args = []any{}
	}
	c.mu.Lock()
	c.nextID++
	id := c.nextID
	waiter := make(chan reply, 1)
	c.waitID, c.waiter = id, waiter
	c.mu.Unlock()
	defer func() {
		c.mu.Lock()
		c.waiter = nil
		c.mu.Unlock()
	}()

	message, err := encode(nil, []any{0, id, method, args}, 0)
	if err != nil {
		return nil, err
	}
	deadline, _ := ctx.Deadline()
	if err := c.write(message, deadline); err != nil {
		c.shutdown(err) // a partial write leaves the stream unusable
		return nil, err
	}
	select {
	case r := <-waiter:
		return r.result, r.err
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-c.done:
		return nil, c.closedErr()
	}
}

func (c *Client) write(message []byte, deadline time.Time) error {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	_ = c.conn.SetWriteDeadline(deadline)
	_, err := c.conn.Write(message)
	return err
}

// ChannelID returns Neovim's channel id for this connection (nvim_get_api_info).
func (c *Client) ChannelID() (int, error) {
	ctx, cancel := context.WithTimeout(context.Background(), channelIDTimeout)
	defer cancel()
	result, err := c.Call(ctx, "nvim_get_api_info")
	if err != nil {
		return 0, err
	}
	info, ok := result.([]any)
	if !ok || len(info) == 0 {
		return 0, errors.New("nvimrpc: malformed api info")
	}
	id, ok := info[0].(int64)
	if !ok {
		return 0, errors.New("nvimrpc: malformed api info")
	}
	return int(id), nil
}

// read is the only reader: it routes replies to the waiting Call and runs Neovim's requests.
func (c *Client) read(d *decoder) {
	for {
		value, err := d.next()
		if err != nil {
			c.shutdown(err)
			return
		}
		message, ok := value.([]any)
		if !ok || len(message) == 0 {
			c.shutdown(errors.New("nvimrpc: malformed message"))
			return
		}
		kind, _ := message[0].(int64)
		switch {
		case kind == 1 && len(message) == 4:
			c.deliver(message)
		case kind == 0 && len(message) == 4:
			method, _ := message[2].(string)
			args, _ := message[3].([]any)
			go c.serve(message[1], method, args)
		case kind == 2 && len(message) == 3:
			method, _ := message[1].(string)
			args, _ := message[2].([]any)
			c.mu.Lock()
			handler := c.onNotification
			c.mu.Unlock()
			if handler != nil {
				handler(method, args)
			}
		}
	}
}

func (c *Client) deliver(message []any) {
	id, ok := message[1].(int64)
	c.mu.Lock()
	waiter := c.waiter
	match := ok && waiter != nil && id == int64(c.waitID)
	if match {
		c.waiter = nil
	}
	c.mu.Unlock()
	if !match {
		return // late reply to an abandoned call
	}
	if message[2] != nil {
		waiter <- reply{err: rpcError(message[2])}
		return
	}
	waiter <- reply{result: message[3]}
}

func rpcError(value any) error {
	if pair, ok := value.([]any); ok && len(pair) == 2 {
		if text, ok := pair[1].(string); ok {
			return fmt.Errorf("nvim: %s", text)
		}
	}
	return errors.New("nvim: error")
}

func (c *Client) serve(id any, method string, args []any) {
	c.mu.Lock()
	handler := c.onRequest
	c.mu.Unlock()
	var result any
	err := errors.New("unsupported_method")
	if handler != nil {
		result, err = handler(method, args)
	}
	var errorValue any
	if err != nil {
		errorValue = []any{1, err.Error()}
		result = nil
	}
	message, encodeErr := encode(nil, []any{1, id, errorValue, result}, 0)
	if encodeErr != nil {
		message, _ = encode(nil, []any{1, id, []any{1, encodeErr.Error()}, nil}, 0)
	}
	if c.write(message, time.Now().Add(responseWriteTimeout)) != nil {
		c.shutdown(net.ErrClosed)
	}
}
