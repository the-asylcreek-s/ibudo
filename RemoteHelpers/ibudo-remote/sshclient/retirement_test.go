package sshclient

import (
	"bytes"
	"context"
	"io"
	"sync"
	"testing"

	"ibudo-remote/internal/protocol"
)

type retirementStream struct {
	mu sync.Mutex
	bytes.Buffer
}

func (s *retirementStream) Read([]byte) (int, error) { return 0, io.EOF }
func (s *retirementStream) Write(data []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.Buffer.Write(data)
}
func (s *retirementStream) Close() error { return nil }

func TestRequestBudgetRejectsBeforeWriteAndRetirementDrainsAcceptedRequest(t *testing.T) {
	t.Parallel()
	stream := &retirementStream{}
	c := &Client{stream: stream, transport: Filesystem, pending: map[string]*Request{}, seen: map[string]bool{}, ignored: map[string]ignoredRequest{}, events: newFrameQueue(), done: make(chan struct{}), requestCount: 4095}
	request, err := c.StartRequest(FilesystemChannel, []byte(`{"method":"fs.stat"}`))
	if err != nil {
		t.Fatal(err)
	}
	before := stream.Len()
	if _, err := c.StartRequest(FilesystemChannel, []byte(`{}`)); err != ErrRequestBudget {
		t.Fatal(err)
	}
	if stream.Len() != before {
		t.Fatal("budget rejection wrote bytes")
	}
	c.Retire()
	select {
	case <-c.Done():
		t.Fatal("retirement discarded accepted request")
	default:
	}
	c.mu.Lock()
	err = c.acceptLocked(Frame{ProtocolVersion: 1, Channel: FilesystemChannel, RequestID: request.id, Sequence: 1, MessageKind: protocol.ResponseKind, Payload: []byte(`{}`)})
	c.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	c.Retire()
	select {
	case <-c.Done():
	default:
		t.Fatal("drained transport stayed open")
	}
	if _, err := request.Next(context.Background()); err != nil {
		t.Fatal("lost queued accepted reply", err)
	}
}

// select evaluates Done after the fast queue check, before choosing a ready case.
type retirementReplyContext struct {
	context.Context
	deliver func()
}

func (c retirementReplyContext) Done() <-chan struct{} {
	c.deliver()
	return nil
}

func TestRetirementPreservesReplyQueuedWhileNextStartsWaiting(t *testing.T) {
	t.Parallel()
	for attempt := 0; attempt < 128; attempt++ {
		c := &Client{stream: &retirementStream{}, transport: Filesystem, pending: map[string]*Request{}, seen: map[string]bool{}, ignored: map[string]ignoredRequest{}, events: newFrameQueue(), done: make(chan struct{})}
		request, err := c.StartRequest(FilesystemChannel, []byte(`{"method":"fs.stat"}`))
		if err != nil {
			t.Fatal(err)
		}
		c.Retire()
		ctx := retirementReplyContext{Context: context.Background(), deliver: func() {
			c.mu.Lock()
			err := c.acceptLocked(Frame{ProtocolVersion: 1, Channel: FilesystemChannel, RequestID: request.id, Sequence: 1, MessageKind: protocol.ResponseKind, Payload: []byte(`{"status":"complete"}`)})
			c.mu.Unlock()
			if err != nil {
				t.Fatal(err)
			}
			c.closeIfDrained()
		}}
		frame, err := request.Next(ctx)
		if err != nil || string(frame.Payload) != `{"status":"complete"}` {
			t.Fatalf("lost acknowledged reply at attempt %d: %v", attempt, err)
		}
		c.mu.Lock()
		bytes, frames, queued := c.queuedBytes[FilesystemChannel], c.queuedFrames[FilesystemChannel], request.queue.bytes
		c.mu.Unlock()
		if bytes != 0 || frames != 0 || queued != 0 {
			t.Fatalf("reply kept queue credits: bytes=%d frames=%d queue=%d", bytes, frames, queued)
		}
	}
}

func TestStatsReportsAdmittedAndPendingRequests(t *testing.T) {
	t.Parallel()
	c := &Client{stream: &retirementStream{}, transport: Filesystem, pending: map[string]*Request{}, seen: map[string]bool{}, ignored: map[string]ignoredRequest{}, events: newFrameQueue(), done: make(chan struct{}), requestCount: 10}
	for i := 0; i < 2; i++ {
		if _, err := c.StartRequest(FilesystemChannel, []byte(`{}`)); err != nil {
			t.Fatal(err)
		}
	}
	if requests, pending := c.Stats(); requests != 12 || pending != 2 {
		t.Fatal(requests, pending)
	}
}
