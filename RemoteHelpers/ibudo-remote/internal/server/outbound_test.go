package server

import (
	"bytes"
	"errors"
	"io"
	"os"
	"sync"
	"testing"
	"time"

	"ibudo-remote/internal/protocol"
)

func TestOutboundSchedulerReservesControlAndSelectsItBeforeRemoteBacklog(t *testing.T) {
	t.Parallel()
	output := newGatedWriter()
	scheduler := newOutboundScheduler(output)
	defer scheduler.close()
	first := testOutboundFrame("remote-0", protocol.RemoteToolChannel)
	firstReceipt, err := scheduler.enqueue(first)
	if err != nil {
		t.Fatal(err)
	}
	<-output.started
	for index := 1; index < maximumOutboundFramesPerChannel; index++ {
		if _, err := scheduler.enqueue(testOutboundFrame("remote-queued", protocol.RemoteToolChannel)); err != nil {
			t.Fatalf("remote %d: %v", index, err)
		}
	}
	if _, err := scheduler.enqueue(testOutboundFrame("remote-overflow", protocol.RemoteToolChannel)); !errors.Is(err, errOutboundQueueFull) {
		t.Fatalf("remote overflow=%v", err)
	}
	controlReceipt, err := scheduler.enqueue(testOutboundFrame("control-health", protocol.ControlChannel))
	if err != nil {
		t.Fatal(err)
	}
	close(output.release)
	select {
	case err := <-firstReceipt:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("first remote write did not complete")
	}
	select {
	case err := <-controlReceipt:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("control starved behind remote backlog")
	}
	lines := bytes.Split(bytes.TrimSpace(output.bytes()), []byte{'\n'})
	if len(lines) < 2 || !bytes.Contains(lines[0], []byte("remote-0")) || !bytes.Contains(lines[1], []byte("control-health")) {
		t.Fatalf("write order=%s", output.bytes())
	}
}

func TestOutboundSchedulerPreservesControlCapacityByBytes(t *testing.T) {
	t.Parallel()
	output := newGatedWriter()
	scheduler := newOutboundScheduler(output)
	defer scheduler.close()
	payload := bytes.Repeat([]byte{'x'}, 450*1024)

	for _, channel := range []protocol.Channel{protocol.RemoteToolChannel, protocol.FilesystemChannel} {
		for index := 0; index < 6; index++ {
			frame := testOutboundFrame("bulk", channel)
			frame.Payload = payload
			if _, err := scheduler.enqueue(frame); err != nil {
				t.Fatalf("%s %d: %v", channel, index, err)
			}
			if index == 0 && channel == protocol.RemoteToolChannel {
				<-output.started
			}
		}
	}
	for index := 0; index < 6; index++ {
		frame := testOutboundFrame("control", protocol.ControlChannel)
		frame.Payload = payload
		if _, err := scheduler.enqueue(frame); err != nil {
			t.Fatalf("reserved control %d: %v", index, err)
		}
	}
	close(output.release)
}

func TestOutboundSchedulerBoundsControlBurst(t *testing.T) {
	t.Parallel()
	output := newGatedWriter()
	scheduler := newOutboundScheduler(output)
	defer scheduler.close()
	if _, err := scheduler.enqueue(testOutboundFrame("remote-first", protocol.RemoteToolChannel)); err != nil {
		t.Fatal(err)
	}
	<-output.started
	if _, err := scheduler.enqueue(testOutboundFrame("remote-next", protocol.RemoteToolChannel)); err != nil {
		t.Fatal(err)
	}
	for index := 0; index < 16; index++ {
		if _, err := scheduler.enqueue(testOutboundFrame("control", protocol.ControlChannel)); err != nil {
			t.Fatal(err)
		}
	}
	close(output.release)
	deadline := time.Now().Add(time.Second)
	for !bytes.Contains(output.bytes(), []byte("remote-next")) && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	lines := bytes.Split(bytes.TrimSpace(output.bytes()), []byte{'\n'})
	for index, line := range lines {
		if bytes.Contains(line, []byte("remote-next")) {
			if index > maximumControlBurst+1 {
				t.Fatalf("non-control starved until line %d", index)
			}
			return
		}
	}
	t.Fatal("queued non-control frame was not written")
}

func TestOutboundSchedulerCloseCancelsBlockedWrite(t *testing.T) {
	t.Parallel()
	output := newCloseReleasingWriter()
	scheduler := newOutboundScheduler(output)
	receipt, err := scheduler.enqueue(testOutboundFrame("blocked", protocol.RemoteToolChannel))
	if err != nil {
		t.Fatal(err)
	}
	<-output.started
	done := make(chan struct{})
	go func() {
		scheduler.close()
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(100 * time.Millisecond):
		t.Fatal("close did not cancel blocked output")
	}
	if err := <-receipt; !errors.Is(err, errOutboundClosed) {
		t.Fatalf("receipt=%v", err)
	}
}

func TestOutboundSchedulerTimeoutClosesUnsupportedDeadlineWriter(t *testing.T) {
	t.Parallel()
	output := newNoDeadlineBlockingWriter(0)
	scheduler := newOutboundSchedulerWithTimeout(output, 25*time.Millisecond)
	remoteReceipt, err := scheduler.enqueue(testOutboundFrame("blocked-remote", protocol.RemoteToolChannel))
	if err != nil {
		t.Fatal(err)
	}
	<-output.started
	controlReceipt, err := scheduler.enqueue(testOutboundFrame("blocked-control", protocol.ControlChannel))
	if err != nil {
		t.Fatal(err)
	}
	for _, receipt := range []<-chan error{remoteReceipt, controlReceipt} {
		select {
		case err := <-receipt:
			if !errors.Is(err, errOutboundWriteTimeout) {
				t.Fatalf("receipt=%v", err)
			}
		case <-time.After(200 * time.Millisecond):
			t.Fatal("receipt remained blocked")
		}
	}
	scheduler.close()
	if output.closeCalls() != 1 {
		t.Fatalf("close calls=%d", output.closeCalls())
	}
	// close waits for the writer only up to the write timeout, so the release can land after it returns.
	select {
	case <-output.writeReturned:
	case <-time.After(5 * time.Second):
		t.Fatal("blocked write goroutine did not exit")
	}
}

func TestCWDReplacementDropsOnlyQueuedOldGenerationBeforeControl(t *testing.T) {
	t.Parallel()
	output := newGatedWriter()
	scheduler := newOutboundScheduler(output)
	defer scheduler.close()
	if _, err := scheduler.enqueue(testOutboundFrame("unrelated-active", protocol.RemoteToolChannel)); err != nil {
		t.Fatal(err)
	}
	<-output.started
	oldReceipt, err := scheduler.enqueueCWD(testOutboundFrame("old-cwd", protocol.RemoteToolChannel), 1)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := scheduler.enqueue(testOutboundFrame("unrelated-queued", protocol.RemoteToolChannel)); err != nil {
		t.Fatal(err)
	}
	if active := scheduler.invalidateCWDGenerationsBefore(2); active != nil {
		t.Fatal("queued cwd reported as active")
	}
	if err := <-oldReceipt; !errors.Is(err, errOutboundCWDInvalidated) {
		t.Fatalf("old receipt=%v", err)
	}
	if _, err := scheduler.enqueue(testOutboundFrame("replacement-control", protocol.ControlChannel)); err != nil {
		t.Fatal(err)
	}
	close(output.release)
	deadline := time.Now().Add(time.Second)
	for !bytes.Contains(output.bytes(), []byte("unrelated-queued")) && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	data := output.bytes()
	if bytes.Contains(data, []byte("old-cwd")) || !bytes.Contains(data, []byte("replacement-control")) || !bytes.Contains(data, []byte("unrelated-queued")) {
		t.Fatalf("output=%s", data)
	}
}

func TestSelectedOldCWDCompletesBeforeReplacementControlCanEnqueue(t *testing.T) {
	t.Parallel()
	output := newGatedWriter()
	scheduler := newOutboundScheduler(output)
	defer scheduler.close()
	oldReceipt, err := scheduler.enqueueCWD(testOutboundFrame("selected-old-cwd", protocol.RemoteToolChannel), 1)
	if err != nil {
		t.Fatal(err)
	}
	<-output.started
	active := scheduler.invalidateCWDGenerationsBefore(2)
	if active == nil {
		t.Fatal("selected cwd was not tracked")
	}
	select {
	case <-active:
		t.Fatal("selected cwd completed before writer release")
	default:
	}
	close(output.release)
	if err := <-active; err != nil {
		t.Fatal(err)
	}
	if _, err := scheduler.enqueue(testOutboundFrame("replacement-control", protocol.ControlChannel)); err != nil {
		t.Fatal(err)
	}
	if err := <-oldReceipt; err != nil {
		t.Fatal(err)
	}
	deadline := time.Now().Add(time.Second)
	for !bytes.Contains(output.bytes(), []byte("replacement-control")) && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	lines := bytes.Split(bytes.TrimSpace(output.bytes()), []byte{'\n'})
	if len(lines) < 2 || !bytes.Contains(lines[0], []byte("selected-old-cwd")) || !bytes.Contains(lines[1], []byte("replacement-control")) {
		t.Fatalf("order=%s", output.bytes())
	}
}

func testOutboundFrame(id string, channel protocol.Channel) protocol.Frame {
	return protocol.Frame{ProtocolVersion: 1, Channel: channel, RequestID: id, Sequence: 0, MessageKind: protocol.RequestKind, Payload: []byte(`{}`)}
}

type gatedWriter struct {
	started chan struct{}
	release chan struct{}
	once    sync.Once
	mu      sync.Mutex
	buffer  bytes.Buffer
}

func newGatedWriter() *gatedWriter {
	return &gatedWriter{started: make(chan struct{}), release: make(chan struct{})}
}
func (writer *gatedWriter) Write(data []byte) (int, error) {
	writer.once.Do(func() { close(writer.started); <-writer.release })
	writer.mu.Lock()
	defer writer.mu.Unlock()
	return writer.buffer.Write(data)
}
func (writer *gatedWriter) bytes() []byte {
	writer.mu.Lock()
	defer writer.mu.Unlock()
	return append([]byte(nil), writer.buffer.Bytes()...)
}

type closeReleasingWriter struct {
	started chan struct{}
	closed  chan struct{}
	once    sync.Once
}

type noDeadlineBlockingWriter struct {
	mu            sync.Mutex
	allowedWrites int
	writes        int
	closes        int
	started       chan struct{}
	closed        chan struct{}
	startOnce     sync.Once
	closeOnce     sync.Once
	returnOnce    sync.Once
	writeReturned chan struct{}
}

func newNoDeadlineBlockingWriter(allowedWrites int) *noDeadlineBlockingWriter {
	return &noDeadlineBlockingWriter{allowedWrites: allowedWrites, started: make(chan struct{}), closed: make(chan struct{}), writeReturned: make(chan struct{})}
}

func (writer *noDeadlineBlockingWriter) Write(data []byte) (int, error) {
	writer.mu.Lock()
	writer.writes++
	allowed := writer.writes <= writer.allowedWrites
	writer.mu.Unlock()
	if allowed {
		return len(data), nil
	}
	writer.startOnce.Do(func() { close(writer.started) })
	<-writer.closed
	writer.returnOnce.Do(func() { close(writer.writeReturned) })
	return 0, os.ErrClosed
}

func (writer *noDeadlineBlockingWriter) SetWriteDeadline(time.Time) error {
	return os.ErrNoDeadline
}

func (writer *noDeadlineBlockingWriter) Close() error {
	writer.mu.Lock()
	writer.closes++
	writer.mu.Unlock()
	writer.closeOnce.Do(func() { close(writer.closed) })
	return nil
}

func (writer *noDeadlineBlockingWriter) closeCalls() int {
	writer.mu.Lock()
	defer writer.mu.Unlock()
	return writer.closes
}

func newCloseReleasingWriter() *closeReleasingWriter {
	return &closeReleasingWriter{started: make(chan struct{}), closed: make(chan struct{})}
}

func (writer *closeReleasingWriter) Write([]byte) (int, error) {
	close(writer.started)
	<-writer.closed
	return 0, io.ErrClosedPipe
}

func (writer *closeReleasingWriter) Close() error {
	writer.once.Do(func() { close(writer.closed) })
	return nil
}
