package server

import (
	"bufio"
	"encoding/json"
	"ibudo-remote/internal/ingress"
	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotetool"
	"io"
	"os"
	"testing"
	"time"
)

func commentBridge(t *testing.T) (*ingressBridge, *bufio.Reader) {
	t.Helper()
	base, err := os.MkdirTemp("/tmp", "ibudo-comment-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(base) })
	entry, err := ingress.Create(base)
	if err != nil {
		t.Fatal(err)
	}
	reader, writer := io.Pipe()
	scheduler := newOutboundScheduler(writer)
	bridge := newIngressBridge(entry, scheduler, protocol.NewTransportState(protocol.Primary), Options{})
	t.Cleanup(func() { bridge.close(); scheduler.close(); reader.Close(); writer.Close() })
	return bridge, bufio.NewReader(reader)
}
func nextComment(t *testing.T, reader *bufio.Reader) protocol.Frame {
	t.Helper()
	line, err := reader.ReadBytes('\n')
	if err != nil {
		t.Fatal(err)
	}
	var frame protocol.Frame
	if err = json.Unmarshal(line, &frame); err != nil {
		t.Fatal(err)
	}
	return frame
}
func TestCommentsWaitForIndividualAppAcknowledgements(t *testing.T) {
	t.Parallel()
	bridge, reader := commentBridge(t)
	results := make(chan error, 2)
	for i := 0; i < 2; i++ {
		go func() {
			_, err := bridge.forwardEditorRequest(remotetool.Request{Method: remotetool.CommentMethod})
			results <- err
		}()
	}
	first, second := nextComment(t, reader), nextComment(t, reader)
	if first.RequestID == second.RequestID {
		t.Fatal("comments coalesced")
	}
	select {
	case <-results:
		t.Fatal("returned before app ACK")
	default:
	}
	first.Sequence = 1
	first.MessageKind = protocol.ResponseKind
	first.Payload = json.RawMessage(`{"status":"ok"}`)
	if err := bridge.routeResponse(first); err != nil {
		t.Fatal(err)
	}
	if err := <-results; err != nil {
		t.Fatal(err)
	}
	second.Sequence = 1
	second.MessageKind = protocol.ErrorKind
	second.Payload = json.RawMessage(`{"code":"stale_tool_context"}`)
	if err := bridge.routeResponse(second); err != nil {
		t.Fatal(err)
	}
	if err := <-results; err == nil || err.Error() != "stale_tool_context" {
		t.Fatalf("rejection: %v", err)
	}
}
func TestCommentTimeoutIgnoresLateAckAndDisconnectReleasesWaiter(t *testing.T) {
	t.Parallel()
	bridge, reader := commentBridge(t)
	bridge.commentTimeout = 50 * time.Millisecond
	result := make(chan error, 1)
	go func() {
		_, err := bridge.forwardEditorRequest(remotetool.Request{Method: remotetool.CommentMethod})
		result <- err
	}()
	frame := nextComment(t, reader)
	select {
	case err := <-result:
		if err == nil || err.Error() != "comment_timeout" {
			t.Fatalf("timeout: %v", err)
		}
	case <-time.After(6 * time.Second):
		t.Fatal("no timeout")
	}
	frame.Sequence = 1
	frame.MessageKind = protocol.ResponseKind
	frame.Payload = json.RawMessage(`{"status":"ok"}`)
	if err := bridge.routeResponse(frame); err != nil {
		t.Fatalf("late ACK: %v", err)
	}
	go func() {
		_, err := bridge.forwardEditorRequest(remotetool.Request{Method: remotetool.CommentMethod})
		result <- err
	}()
	nextComment(t, reader)
	bridge.close()
	select {
	case err := <-result:
		if err == nil {
			t.Fatal("disconnect accepted")
		}
	case <-time.After(time.Second):
		t.Fatal("waiter leaked")
	}
}
