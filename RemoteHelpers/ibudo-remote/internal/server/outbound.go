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

type outboundScheduler struct {
	output          io.WriteCloser
	mu              sync.Mutex
	queues          map[protocol.Channel][]outboundItem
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
	active          *outboundItem
}

func newOutboundScheduler(output io.Writer) *outboundScheduler {
	return newOutboundSchedulerWithTimeout(output, outboundWriteDeadline)
}

func newOutboundSchedulerWithTimeout(output io.Writer, timeout time.Duration) *outboundScheduler {
	ownedOutput, ok := output.(io.WriteCloser)
	if !ok {
		ownedOutput = writeCloserAdapter{Writer: output}
	}
	scheduler := &outboundScheduler{output: ownedOutput, queues: map[protocol.Channel][]outboundItem{}, frames: map[protocol.Channel]int{}, bytes: map[protocol.Channel]int{}, nextNonControl: protocol.RemoteToolChannel, wake: make(chan struct{}, 1), done: make(chan struct{}), stopped: make(chan struct{}), failure: make(chan error, 1), writeTimeout: timeout}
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
		queue := scheduler.queues[frame.Channel]
		for i, item := range queue {
			if item.toolSnapshot {
				receipt := make(chan error, 1)
				scheduler.bytes[frame.Channel] += len(data) - len(item.data)
				scheduler.totalBytes += len(data) - len(item.data)
				queue[i] = outboundItem{data: data, receipt: receipt, channel: frame.Channel, toolSnapshot: true}
				item.receipt <- nil
				close(item.receipt)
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
	scheduler.queues[frame.Channel] = append(scheduler.queues[frame.Channel], outboundItem{data: data, receipt: receipt, channel: frame.Channel, cwdGeneration: generation, toolSnapshot: toolSnapshot})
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

func (scheduler *outboundScheduler) invalidateCWDGenerationsBefore(generation uint64) <-chan error {
	scheduler.mu.Lock()
	defer scheduler.mu.Unlock()
	queue := scheduler.queues[protocol.RemoteToolChannel]
	retained := queue[:0]
	for _, item := range queue {
		if item.cwdGeneration > 0 && item.cwdGeneration < generation {
			scheduler.frames[item.channel]--
			scheduler.bytes[item.channel] -= len(item.data)
			scheduler.totalFrames--
			scheduler.totalBytes -= len(item.data)
			item.receipt <- errOutboundCWDInvalidated
			close(item.receipt)
			continue
		}
		retained = append(retained, item)
	}
	scheduler.queues[protocol.RemoteToolChannel] = retained
	if scheduler.active != nil && scheduler.active.cwdGeneration > 0 && scheduler.active.cwdGeneration < generation {
		return scheduler.active.receipt
	}
	return nil
}

func (scheduler *outboundScheduler) writeLoop() {
	defer close(scheduler.stopped)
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
	controlQueue := scheduler.queues[protocol.ControlChannel]
	hasNonControl := len(scheduler.queues[protocol.RemoteToolChannel]) > 0 || len(scheduler.queues[protocol.FilesystemChannel]) > 0 || len(scheduler.queues[protocol.GitChannel]) > 0
	if len(controlQueue) > 0 && (scheduler.controlBurst < maximumControlBurst || !hasNonControl) {
		scheduler.queues[protocol.ControlChannel] = controlQueue[1:]
		scheduler.controlBurst++
		item := controlQueue[0]
		scheduler.active = &item
		return item, true
	}
	channels := []protocol.Channel{scheduler.nextNonControl, protocol.FilesystemChannel}
	if scheduler.nextNonControl == protocol.FilesystemChannel {
		channels[1] = protocol.RemoteToolChannel
	}
	channels = append(channels, protocol.GitChannel)
	for _, channel := range channels {
		if queue := scheduler.queues[channel]; len(queue) > 0 {
			scheduler.queues[channel] = queue[1:]
			scheduler.controlBurst = 0
			if channel == protocol.RemoteToolChannel {
				scheduler.nextNonControl = protocol.FilesystemChannel
			} else {
				scheduler.nextNonControl = protocol.RemoteToolChannel
			}
			item := queue[0]
			scheduler.active = &item
			return item, true
		}
	}
	if len(controlQueue) > 0 {
		scheduler.queues[protocol.ControlChannel] = controlQueue[1:]
		scheduler.controlBurst++
		item := controlQueue[0]
		scheduler.active = &item
		return item, true
	}
	return outboundItem{}, false
}

func (scheduler *outboundScheduler) write(data []byte) error {
	if deadlineWriter, ok := scheduler.output.(interface{ SetWriteDeadline(time.Time) error }); ok {
		_ = deadlineWriter.SetWriteDeadline(time.Now().Add(scheduler.writeTimeout))
	}
	result := make(chan error, 1)
	go func() { result <- writeFull(scheduler.output, data) }()
	timer := time.NewTimer(scheduler.writeTimeout)
	defer timer.Stop()
	select {
	case err := <-result:
		return err
	case <-timer.C:
		scheduler.closeOutput()
		return scheduler.joinWrite(result, errOutboundWriteTimeout)
	case <-scheduler.done:
		scheduler.closeOutput()
		return scheduler.joinWrite(result, errOutboundClosed)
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
	if scheduler.active != nil && scheduler.active.receipt == item.receipt {
		scheduler.active = nil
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
	for channel, queue := range scheduler.queues {
		for _, item := range queue {
			item.receipt <- reason
			close(item.receipt)
		}
		scheduler.queues[channel] = nil
	}
}

func (scheduler *outboundScheduler) failures() <-chan error {
	return scheduler.failure
}

func (scheduler *outboundScheduler) close() {
	scheduler.closeOnce.Do(func() {
		scheduler.mu.Lock()
		scheduler.closed = true
		for channel, queue := range scheduler.queues {
			for _, item := range queue {
				item.receipt <- errOutboundClosed
				close(item.receipt)
			}
			scheduler.queues[channel] = nil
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
