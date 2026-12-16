package server

import (
	"errors"
	"io"
	"sync"
	"time"

	"ibudo-remote/internal/protocol"
)

const maximumOutboundFramesPerChannel = 64
const maximumOutboundBytesPerChannel = 4 * 1024 * 1024
const maximumOutboundFramesTotal = 72
const maximumOutboundBytesTotal = 12 * 1024 * 1024
const reservedControlAdmissions = 8
const reservedControlBytes = maximumOutboundBytesPerChannel
const maximumControlBurst = 8
const outboundWriteDeadline = time.Second

var errOutboundQueueFull = errors.New("outbound queue full")
var errOutboundClosed = errors.New("outbound scheduler closed")
var errOutboundWriteTimeout = errors.New("outbound write timeout")
var errOutboundCWDInvalidated = errors.New("outbound cwd generation invalidated")

type outboundItem struct {
	data          []byte
	receipt       chan error
	channel       protocol.Channel
	cwdGeneration uint64
	toolSnapshot  bool
}

// itemRing is a growable FIFO that reuses its backing array and clears popped slots.
type itemRing struct {
	items []outboundItem
	head  int
	count int
}

func (r *itemRing) push(item outboundItem) {
	if r.count == len(r.items) {
		grown := make([]outboundItem, max(8, 2*len(r.items)))
		for i := 0; i < r.count; i++ {
			grown[i] = r.items[(r.head+i)%len(r.items)]
		}
		r.items, r.head = grown, 0
	}
	r.items[(r.head+r.count)%len(r.items)] = item
	r.count++
}

func (r *itemRing) pop() outboundItem {
	item := r.items[r.head]
	r.items[r.head] = outboundItem{}
	r.head = (r.head + 1) % len(r.items)
	r.count--
	return item
}

func (r *itemRing) at(i int) *outboundItem { return &r.items[(r.head+i)%len(r.items)] }

// retain keeps the items for which keep returns true, in order, and hands the rest to drop.
func (r *itemRing) retain(keep func(*outboundItem) bool, drop func(outboundItem)) {
	kept := 0
	for i := 0; i < r.count; i++ {
		item := r.at(i)
		if keep(item) {
			*r.at(kept) = *item
			kept++
			continue
		}
		drop(*item)
	}
	for i := kept; i < r.count; i++ {
		*r.at(i) = outboundItem{}
	}
	r.count = kept
}

type outboundScheduler struct {
	output          io.WriteCloser
	mu              sync.Mutex
	queues          map[protocol.Channel]*itemRing
	frames          map[protocol.Channel]int
	bytes           map[protocol.Channel]int
	totalFrames     int
	totalBytes      int
	nextNonControl  protocol.Channel
	controlBurst    int
	wake            chan struct{}
	done            chan struct{}
	stopped         chan struct{}
	failure         chan error
	closeOnce       sync.Once
	outputCloseOnce sync.Once
	failureOnce     sync.Once
	writeTimeout    time.Duration
	closed          bool
	active          outboundItem
	hasActive       bool
	jobs            chan []byte
	results         chan error
	writeTimer      *time.Timer
}

func newOutboundScheduler(output io.Writer) *outboundScheduler {
	return newOutboundSchedulerWithTimeout(output, outboundWriteDeadline)
}

func newOutboundSchedulerWithTimeout(output io.Writer, timeout time.Duration) *outboundScheduler {
	ownedOutput, ok := output.(io.WriteCloser)
	if !ok {
		ownedOutput = writeCloserAdapter{Writer: output}
	}
	scheduler := &outboundScheduler{output: ownedOutput, queues: map[protocol.Channel]*itemRing{}, frames: map[protocol.Channel]int{}, bytes: map[protocol.Channel]int{}, nextNonControl: protocol.RemoteToolChannel, wake: make(chan struct{}, 1), done: make(chan struct{}), stopped: make(chan struct{}), failure: make(chan error, 1), writeTimeout: timeout, jobs: make(chan []byte), results: make(chan error, 1), writeTimer: time.NewTimer(timeout)}
	scheduler.writeTimer.Stop()
	go scheduler.writer()
	go scheduler.writeLoop()
	return scheduler
}

func (scheduler *outboundScheduler) enqueue(frame protocol.Frame) (<-chan error, error) {
	return scheduler.enqueueWithCWDGeneration(frame, 0)
}

func (scheduler *outboundScheduler) enqueueCWD(frame protocol.Frame, generation uint64) (<-chan error, error) {
	if generation == 0 {
		return nil, errors.New("invalid cwd generation")
	}
	return scheduler.enqueueWithCWDGeneration(frame, generation)
}

func (scheduler *outboundScheduler) enqueueToolSnapshot(frame protocol.Frame) (<-chan error, error) {
	return scheduler.enqueueItem(frame, 0, true)
}
func (scheduler *outboundScheduler) enqueueWithCWDGeneration(frame protocol.Frame, generation uint64) (<-chan error, error) {
	return scheduler.enqueueItem(frame, generation, false)
}
func (scheduler *outboundScheduler) enqueueItem(frame protocol.Frame, generation uint64, toolSnapshot bool) (<-chan error, error) {
	data, err := protocol.EncodeFrameLine(frame)
	if err != nil {
		return nil, err
	}
	scheduler.mu.Lock()
	defer scheduler.mu.Unlock()
	if scheduler.closed {
		return nil, errOutboundClosed
	}
	if toolSnapshot {
		queue := scheduler.queue(frame.Channel)
		for i := 0; i < queue.count; i++ {
			item := queue.at(i)
			if item.toolSnapshot {
				receipt := make(chan error, 1)
				scheduler.bytes[frame.Channel] += len(data) - len(item.data)
				scheduler.totalBytes += len(data) - len(item.data)
				replaced := item.receipt
				*item = outboundItem{data: data, receipt: receipt, channel: frame.Channel, toolSnapshot: true}
				replaced <- nil
				close(replaced)
				return receipt, nil
			}
		}
	}
	if scheduler.frames[frame.Channel] >= maximumOutboundFramesPerChannel || scheduler.bytes[frame.Channel]+len(data) > maximumOutboundBytesPerChannel {
		return nil, errOutboundQueueFull
	}
	if scheduler.totalFrames >= maximumOutboundFramesTotal || scheduler.totalBytes+len(data) > maximumOutboundBytesTotal {
		return nil, errOutboundQueueFull
	}
	if frame.Channel != protocol.ControlChannel {
		if scheduler.totalFrames >= maximumOutboundFramesTotal-reservedControlAdmissions || scheduler.totalBytes+len(data) > maximumOutboundBytesTotal-reservedControlBytes {
			return nil, errOutboundQueueFull
		}
	}
	receipt := make(chan error, 1)
	scheduler.queue(frame.Channel).push(outboundItem{data: data, receipt: receipt, channel: frame.Channel, cwdGeneration: generation, toolSnapshot: toolSnapshot})
	scheduler.frames[frame.Channel]++
	scheduler.bytes[frame.Channel] += len(data)
	scheduler.totalFrames++
	scheduler.totalBytes += len(data)
	select {
	case scheduler.wake <- struct{}{}:
	default:
	}
	return receipt, nil
}

func (scheduler *outboundScheduler) queue(channel protocol.Channel) *itemRing {
	queue := scheduler.queues[channel]
	if queue == nil {
		queue = &itemRing{}
		scheduler.queues[channel] = queue
	}
	return queue
}

func (scheduler *outboundScheduler) invalidateCWDGenerationsBefore(generation uint64) <-chan error {
	scheduler.mu.Lock()
	defer scheduler.mu.Unlock()
	scheduler.queue(protocol.RemoteToolChannel).retain(func(item *outboundItem) bool {
		return item.cwdGeneration == 0 || item.cwdGeneration >= generation
	}, func(item outboundItem) {
		scheduler.frames[item.channel]--
		scheduler.bytes[item.channel] -= len(item.data)
		scheduler.totalFrames--
		scheduler.totalBytes -= len(item.data)
		item.receipt <- errOutboundCWDInvalidated
		close(item.receipt)
	})
	if scheduler.hasActive && scheduler.active.cwdGeneration > 0 && scheduler.active.cwdGeneration < generation {
		return scheduler.active.receipt
	}
	return nil
}

func (scheduler *outboundScheduler) writeLoop() {
	defer close(scheduler.stopped)
	defer close(scheduler.jobs)
	for {
		item, ok := scheduler.next()
		if ok {
			err := scheduler.write(item.data)
			scheduler.complete(item, err)
			if err != nil {
				scheduler.fail(err)
				return
			}
			continue
		}
		select {
		case <-scheduler.done:
			return
		case <-scheduler.wake:
		}
	}
}

func (scheduler *outboundScheduler) next() (outboundItem, bool) {
	scheduler.mu.Lock()
	defer scheduler.mu.Unlock()
	controlQueue := scheduler.queue(protocol.ControlChannel)
	hasNonControl := scheduler.queue(protocol.RemoteToolChannel).count > 0 || scheduler.queue(protocol.FilesystemChannel).count > 0 || scheduler.queue(protocol.GitChannel).count > 0
	if controlQueue.count > 0 && (scheduler.controlBurst < maximumControlBurst || !hasNonControl) {
		scheduler.controlBurst++
		return scheduler.activate(controlQueue.pop()), true
	}
	channels := [3]protocol.Channel{scheduler.nextNonControl, protocol.FilesystemChannel, protocol.GitChannel}
	if scheduler.nextNonControl == protocol.FilesystemChannel {
		channels[1] = protocol.RemoteToolChannel
	}
	for _, channel := range channels {
		if queue := scheduler.queue(channel); queue.count > 0 {
			scheduler.controlBurst = 0
			if channel == protocol.RemoteToolChannel {
				scheduler.nextNonControl = protocol.FilesystemChannel
			} else {
				scheduler.nextNonControl = protocol.RemoteToolChannel
			}
			return scheduler.activate(queue.pop()), true
		}
	}
	if controlQueue.count > 0 {
		scheduler.controlBurst++
		return scheduler.activate(controlQueue.pop()), true
	}
	return outboundItem{}, false
}

func (scheduler *outboundScheduler) activate(item outboundItem) outboundItem {
	scheduler.active, scheduler.hasActive = item, true
	return item
}

// writer performs the blocking writes so write can enforce a deadline without a goroutine per frame.
func (scheduler *outboundScheduler) writer() {
	for data := range scheduler.jobs {
		scheduler.results <- writeFull(scheduler.output, data)
	}
}

func (scheduler *outboundScheduler) write(data []byte) error {
	if deadlineWriter, ok := scheduler.output.(interface{ SetWriteDeadline(time.Time) error }); ok {
		_ = deadlineWriter.SetWriteDeadline(time.Now().Add(scheduler.writeTimeout))
	}
	scheduler.jobs <- data
	scheduler.writeTimer.Reset(scheduler.writeTimeout)
	defer scheduler.writeTimer.Stop()
	select {
	case err := <-scheduler.results:
		// close() shuts the output, so a write it cut short reports the close, not the pipe.
		select {
		case <-scheduler.done:
			if err != nil {
				return errOutboundClosed
			}
		default:
		}
		return err
	case <-scheduler.writeTimer.C:
		scheduler.closeOutput()
		return scheduler.joinWrite(scheduler.results, errOutboundWriteTimeout)
	case <-scheduler.done:
		scheduler.closeOutput()
		return scheduler.joinWrite(scheduler.results, errOutboundClosed)
	}
}

func writeFull(output io.Writer, data []byte) error {
	for len(data) > 0 {
		written, err := output.Write(data)
		if err != nil {
			return err
		}
		if written <= 0 {
			return io.ErrShortWrite
		}
		data = data[written:]
	}
	return nil
}

func (scheduler *outboundScheduler) joinWrite(result <-chan error, reason error) error {
	select {
	case <-result:
	case <-time.After(scheduler.writeTimeout):
	}
	return reason
}

func (scheduler *outboundScheduler) closeOutput() {
	scheduler.outputCloseOnce.Do(func() {
		_ = scheduler.output.Close()
	})
}

type writeCloserAdapter struct {
	io.Writer
}

func (writeCloserAdapter) Close() error {
	return nil
}

func (scheduler *outboundScheduler) complete(item outboundItem, err error) {
	scheduler.mu.Lock()
	scheduler.frames[item.channel]--
	scheduler.bytes[item.channel] -= len(item.data)
	scheduler.totalFrames--
	scheduler.totalBytes -= len(item.data)
	if scheduler.hasActive && scheduler.active.receipt == item.receipt {
		scheduler.active, scheduler.hasActive = outboundItem{}, false
	}
	scheduler.mu.Unlock()
	item.receipt <- err
	close(item.receipt)
}

func (scheduler *outboundScheduler) fail(reason error) {
	scheduler.closeOutput()
	scheduler.failureOnce.Do(func() { scheduler.failure <- reason })
	scheduler.mu.Lock()
	defer scheduler.mu.Unlock()
	scheduler.closed = true
	for _, queue := range scheduler.queues {
		for queue.count > 0 {
			item := queue.pop()
			item.receipt <- reason
			close(item.receipt)
		}
	}
}

func (scheduler *outboundScheduler) failures() <-chan error {
	return scheduler.failure
}

func (scheduler *outboundScheduler) close() {
	scheduler.closeOnce.Do(func() {
		scheduler.mu.Lock()
		scheduler.closed = true
		for _, queue := range scheduler.queues {
			for queue.count > 0 {
				item := queue.pop()
				item.receipt <- errOutboundClosed
				close(item.receipt)
			}
		}
		scheduler.mu.Unlock()
		close(scheduler.done)
		scheduler.closeOutput()
		select {
		case <-scheduler.stopped:
		case <-time.After(scheduler.writeTimeout):
		}
	})
}
