package sshclient

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"io"
	"sync"
	"time"

	"ibudo-remote/internal/protocol"
)

type Client struct {
	retiring     bool
	requestCount int
	incoming     map[string]bool
	queuedBytes  map[Channel]int
	queuedFrames map[Channel]int
	mu           sync.Mutex
	writeMu      sync.Mutex
	stream       io.ReadWriteCloser
	transport    Transport
	capabilities []Capability
	pending      map[string]*Request
	seen         map[string]bool
	ignored      map[string]ignoredRequest
	events       *frameQueue
	slotChanged  chan struct{}
	done         chan struct{}
	err          error
	lastInbound  time.Time
}
type ignoredRequest struct {
	channel     Channel
	keepHistory bool
}
type queuedFrame struct {
	frame     Frame
	wireBytes int
}
type frameQueue struct {
	frames chan queuedFrame
	bytes  int
}
type Request struct {
	client         *Client
	id             string
	channel        Channel
	inputSequence  uint64
	outputSequence uint64
	queue          *frameQueue
	complete       bool
	health         bool
}

func newFrameQueue() *frameQueue { return &frameQueue{frames: make(chan queuedFrame, 64)} }

func Connect(ctx context.Context, stream io.ReadWriteCloser, transport Transport, artifact *Artifact) (*Client, error) {
	handshakeCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	stop := context.AfterFunc(handshakeCtx, func() { stream.Close() })
	reader := bufio.NewReaderSize(stream, protocol.MaximumFrameBytes+1)
	capabilities, err := handshake(reader, stream, transport, artifact)
	stop()
	if err != nil || handshakeCtx.Err() != nil {
		stream.Close()
		if handshakeCtx.Err() != nil {
			err = handshakeCtx.Err()
		}
		return nil, err
	}
	c := &Client{stream: stream, transport: transport, capabilities: capabilities, pending: map[string]*Request{}, seen: map[string]bool{}, ignored: map[string]ignoredRequest{}, events: newFrameQueue(), done: make(chan struct{}), lastInbound: time.Now()}
	go c.read(reader)
	go func() {
		select {
		case <-ctx.Done():
			c.Close()
		case <-c.done:
		}
	}()
	return c, nil
}
func (c *Client) Done() <-chan struct{}      { return c.done }
func (c *Client) Capabilities() []Capability { return append([]Capability(nil), c.capabilities...) }
func (c *Client) LastInbound() time.Time {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.lastInbound
}

func (c *Client) Health(ctx context.Context) error {
	r, err := c.startRequest(ctx, ControlChannel, []byte(protocol.HealthPayload), true)
	if err != nil {
		return err
	}
	_, err = r.Next(ctx)
	return err
}

func (c *Client) notifySlotLocked() {
	if c.slotChanged != nil {
		close(c.slotChanged)
		c.slotChanged = nil
	}
}

func (c *Client) Close() { c.fail(ErrClosed) }
func (c *Client) fail(err error) {
	c.mu.Lock()
	if c.err != nil {
		c.mu.Unlock()
		return
	}
	c.err = err
	c.notifySlotLocked()
	close(c.done)
	c.mu.Unlock()
	c.stream.Close()
}
func (c *Client) writeLine(line []byte) error {
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	return c.writeLineLocked(line)
}
func (c *Client) StartRequest(channel Channel, payload []byte) (*Request, error) {
	return c.startRequest(nil, channel, payload, false)
}

// StartRequestContext waits for a concurrency slot on the transport when the
// pending limit is reached, instead of failing with ErrClosed.
func (c *Client) StartRequestContext(ctx context.Context, channel Channel, payload []byte) (*Request, error) {
	return c.startRequest(ctx, channel, payload, false)
}

func (c *Client) startRequest(ctx context.Context, channel Channel, payload []byte, health bool) (*Request, error) {
	expected := ControlChannel
	if c.transport == Filesystem {
		expected = FilesystemChannel
	}
	if c.transport == Git {
		expected = GitChannel
	}
	if channel != expected {
		return nil, ErrProtocol
	}
	var random [16]byte
	if _, err := rand.Read(random[:]); err != nil {
		return nil, err
	}
	id := hex.EncodeToString(random[:])
	line, err := protocol.EncodeFrameLine(Frame{ProtocolVersion: 1, Channel: channel, RequestID: id, MessageKind: protocol.RequestKind, Payload: payload})
	if err != nil {
		return nil, err
	}
	r := &Request{client: c, id: id, channel: channel, inputSequence: 1, outputSequence: 1, queue: newFrameQueue(), health: health}
	limit := 32
	if c.transport == Git {
		limit = 8
	}
	budget := 4096
	if c.transport == Primary {
		budget = 1024
	}
	c.mu.Lock()
	for {
		if c.err != nil {
			c.mu.Unlock()
			return nil, ErrClosed
		}
		if c.retiring || (!health && c.requestCount >= budget) || (health && len(c.ignored) >= budget) {
			c.mu.Unlock()
			return nil, ErrRequestBudget
		}
		if len(c.pending) < limit {
			break
		}
		if ctx == nil {
			c.mu.Unlock()
			return nil, ErrClosed
		}
		if c.slotChanged == nil {
			c.slotChanged = make(chan struct{})
		}
		wait := c.slotChanged
		c.mu.Unlock()
		select {
		case <-wait:
		case <-c.done:
			return nil, ErrClosed
		case <-ctx.Done():
			return nil, ctx.Err()
		}
		c.mu.Lock()
	}
	if !health {
		c.requestCount++
	}
	c.pending[id], c.seen[id] = r, true
	c.mu.Unlock()
	if err := c.writeLine(line); err != nil {
		return nil, err
	}
	return r, nil
}
func (c *Client) Request(ctx context.Context, channel Channel, payload []byte) (Frame, error) {
	r, err := c.StartRequestContext(ctx, channel, payload)
	if err != nil {
		return Frame{}, err
	}
	return r.Next(ctx)
}
func (c *Client) next(ctx context.Context, q *frameQueue) (Frame, error) {
	var frame queuedFrame
	select {
	case frame = <-q.frames:
	default:
		select {
		case frame = <-q.frames:
		case <-ctx.Done():
			return Frame{}, ctx.Err()
		case <-c.done:
			// Retirement closes done after queuing the final acknowledged reply.
			select {
			case frame = <-q.frames:
			default:
				c.mu.Lock()
				err := c.err
				c.mu.Unlock()
				return Frame{}, err
			}
		}
	}
	c.mu.Lock()
	q.bytes -= frame.wireBytes
	c.queuedBytes[frame.frame.Channel] -= frame.wireBytes
	c.queuedFrames[frame.frame.Channel]--
	c.mu.Unlock()
	return frame.frame, nil
}
func (r *Request) Next(ctx context.Context) (Frame, error) {
	frame, err := r.client.next(ctx, r.queue)
	if ctx.Err() != nil {
		r.Cancel()
	}
	return frame, err
}
func (c *Client) NextEvent(ctx context.Context) (Frame, error) { return c.next(ctx, c.events) }
func (r *Request) Input(payload []byte) error {
	c := r.client
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	c.mu.Lock()
	if c.transport != Git || r.complete || c.err != nil {
		c.mu.Unlock()
		return ErrClosed
	}
	sequence := r.inputSequence
	r.inputSequence++
	c.mu.Unlock()
	return c.writeLocked(Frame{ProtocolVersion: 1, Channel: r.channel, RequestID: r.id, Sequence: sequence, MessageKind: protocol.EventKind, Payload: payload})
}
func (c *Client) writeLocked(frame Frame) error {
	line, err := protocol.EncodeFrameLine(frame)
	if err != nil {
		return err
	}
	return c.writeLineLocked(line)
}
func (c *Client) writeLineLocked(line []byte) error {
	timer := time.AfterFunc(30*time.Second, func() { c.fail(ErrClosed) })
	defer timer.Stop()
	for len(line) > 0 {
		n, err := c.stream.Write(line)
		if err != nil {
			c.fail(err)
			return err
		}
		if n == 0 {
			c.fail(io.ErrShortWrite)
			return io.ErrShortWrite
		}
		line = line[n:]
	}
	return nil
}
func (r *Request) Cancel() {
	c := r.client
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	c.mu.Lock()
	// A caller can cancel after the terminal reply was queued but before it
	// consumed that reply. Return its channel credits even in that race.
drain:
	for {
		select {
		case queued := <-r.queue.frames:
			r.queue.bytes -= queued.wireBytes
			c.queuedBytes[queued.frame.Channel] -= queued.wireBytes
			c.queuedFrames[queued.frame.Channel]--
		default:
			break drain
		}
	}
	if r.complete || c.err != nil {
		c.mu.Unlock()
		return
	}
	sequence := r.inputSequence
	r.inputSequence++
	if c.transport != Git {
		delete(c.pending, r.id)
		c.notifySlotLocked()
		c.ignored[r.id] = ignoredRequest{r.channel, !r.health}
		r.complete = true
	}
	c.mu.Unlock()
	c.writeLocked(Frame{ProtocolVersion: 1, Channel: r.channel, RequestID: r.id, Sequence: sequence, MessageKind: protocol.CancellationKind, Payload: []byte{}})
	c.closeIfDrained()
	if c.transport == Git {
		time.AfterFunc(3*time.Second, func() {
			c.mu.Lock()
			pending := !r.complete
			c.mu.Unlock()
			if pending {
				c.fail(ErrClosed)
			}
		})
	}
}

func (c *Client) read(reader *bufio.Reader) {
	for {
		line, err := readLine(reader)
		if err != nil {
			c.fail(err)
			return
		}
		frame, err := decodeFrame(line, c.transport)
		if err != nil {
			c.fail(err)
			return
		}
		c.mu.Lock()
		err = c.acceptLocked(frame, len(line))
		if err == nil {
			c.lastInbound = time.Now()
		}
		drained := c.retiring && len(c.pending) == 0 && len(c.incoming) == 0
		c.mu.Unlock()
		if drained && err == nil {
			c.fail(ErrClosed)
			return
		}
		if err != nil {
			c.fail(err)
			return
		}
	}
}
func (c *Client) enqueueLocked(q *frameQueue, frame Frame, wireBytes int) error {
	if c.queuedBytes == nil {
		c.queuedBytes = map[Channel]int{}
		c.queuedFrames = map[Channel]int{}
	}
	if c.queuedBytes[frame.Channel]+wireBytes > 4*1024*1024 || c.queuedFrames[frame.Channel] >= 64 {
		return errors.New("helper channel queue overflow")
	}
	if q.bytes+wireBytes > 4*1024*1024 {
		return errors.New("helper queue overflow")
	}
	select {
	case q.frames <- queuedFrame{frame, wireBytes}:
		q.bytes += wireBytes
		c.queuedBytes[frame.Channel] += wireBytes
		c.queuedFrames[frame.Channel]++
		return nil
	default:
		return errors.New("helper queue overflow")
	}
}
func (c *Client) acceptLocked(frame Frame, rawSize ...int) error {
	wireBytes := 0
	if len(rawSize) > 0 {
		wireBytes = rawSize[0]
	} else {
		line, _ := protocol.EncodeFrameLine(frame)
		wireBytes = len(line)
	}
	if request, ok := c.ignored[frame.RequestID]; ok {
		if frame.Channel != request.channel || frame.Sequence != 1 || (frame.MessageKind != protocol.ResponseKind && frame.MessageKind != protocol.ErrorKind) {
			return ErrProtocol
		}
		delete(c.ignored, frame.RequestID)
		if !request.keepHistory {
			delete(c.seen, frame.RequestID)
		}
		return nil
	}
	if r := c.pending[frame.RequestID]; r != nil {
		if frame.Channel != r.channel || frame.Sequence != r.outputSequence {
			return ErrProtocol
		}
		if frame.MessageKind == protocol.EventKind && c.transport == Git {
			r.outputSequence++
			return c.enqueueLocked(r.queue, frame, wireBytes)
		}
		if frame.MessageKind != protocol.ResponseKind && frame.MessageKind != protocol.ErrorKind {
			return ErrProtocol
		}
		r.complete = true
		delete(c.pending, r.id)
		c.notifySlotLocked()
		// Completed heartbeats must not consume the primary session's finite
		// request history during otherwise idle hours.
		if r.health {
			delete(c.seen, r.id)
		}
		return c.enqueueLocked(r.queue, frame, wireBytes)
	}
	if c.transport != Primary {
		return ErrProtocol
	}
	if frame.Channel == RemoteToolChannel && frame.MessageKind == protocol.EventKind && frame.Sequence == 0 {
		return c.enqueueLocked(c.events, frame, wireBytes)
	}
	if frame.Channel == RemoteToolChannel && frame.MessageKind == protocol.RequestKind && frame.Sequence == 0 && !c.seen[frame.RequestID] && len(c.seen) < 4096 {
		if len(c.incoming) >= 32 {
			return ErrProtocol
		}
		if c.incoming == nil {
			c.incoming = map[string]bool{}
		}
		c.incoming[frame.RequestID] = true
		c.seen[frame.RequestID] = true
		return c.enqueueLocked(c.events, frame, wireBytes)
	}
	if frame.Channel == RemoteToolChannel && frame.MessageKind == protocol.CancellationKind && frame.Sequence == 1 && c.incoming[frame.RequestID] {
		delete(c.incoming, frame.RequestID)
		return c.enqueueLocked(c.events, frame, wireBytes)
	}
	return ErrProtocol
}
