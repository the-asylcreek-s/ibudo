package sshclient

import (
	"bufio"
	"context"
	"encoding/json"
	"net"
	"strings"
	"testing"
	"time"

	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotetool"
)

func TestToolReplyCompletesOnlyOwnedRequest(t *testing.T) {
	t.Parallel()
	local, remote := net.Pipe()
	defer remote.Close()
	c := &Client{stream: local, transport: Primary, events: newFrameQueue(), seen: map[string]bool{}, done: make(chan struct{})}
	defer c.Close()
	request := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: "tool-comment-one", MessageKind: protocol.RequestKind, Payload: []byte(`{}`)}
	if err := c.acceptLocked(request); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	if _, err := c.NextEvent(ctx); err != nil {
		t.Fatal(err)
	}
	done := make(chan error, 1)
	go func() { done <- c.ReplyTool(request.RequestID, "") }()
	line, err := bufio.NewReader(remote).ReadBytes('\n')
	if err != nil {
		t.Fatal(err)
	}
	frame, err := protocol.DecodeFrameLine(line, Primary)
	if err != nil || frame.Sequence != 1 || frame.MessageKind != protocol.ResponseKind || string(frame.Payload) != `{"status":"ok"}` {
		t.Fatal(frame, err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if err := c.ReplyTool(request.RequestID, ""); err == nil {
		t.Fatal("duplicate reply accepted")
	}
	if err := c.acceptLocked(request); err == nil {
		t.Fatal("duplicate remote request accepted")
	}
}

func TestToolCancellationRetiresPendingRequest(t *testing.T) {
	t.Parallel()
	c := &Client{transport: Primary, events: newFrameQueue(), seen: map[string]bool{}}
	request := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: "tool-comment-two", MessageKind: protocol.RequestKind, Payload: []byte(`{}`)}
	if err := c.acceptLocked(request); err != nil {
		t.Fatal(err)
	}
	request.Sequence, request.MessageKind = 1, protocol.CancellationKind
	if err := c.acceptLocked(request); err != nil {
		t.Fatal(err)
	}
	if c.incoming[request.RequestID] {
		t.Fatal("cancelled request retained")
	}
	if err := c.ReplyTool(request.RequestID, ""); err == nil {
		t.Fatal("cancelled reply accepted")
	}
}

func TestDecodeToolSnapshotAcceptsSnapshotLargerThanMessageLimit(t *testing.T) {
	t.Parallel()
	large := "/" + strings.Repeat("a", 40*1024)
	payload, err := json.Marshal(ToolSnapshot{Method: "tool.snapshot", Registrations: []remotetool.Registration{{Buffers: []string{large}}}})
	if err != nil {
		t.Fatal(err)
	}
	frame := Frame{ProtocolVersion: 1, Channel: RemoteToolChannel, RequestID: "tool-snapshot-large", MessageKind: protocol.EventKind, Payload: payload}
	snapshot, err := DecodeToolSnapshot(frame)
	if err != nil || snapshot.Registrations[0].Buffers[0] != large {
		t.Fatalf("40 KiB snapshot: %v", err)
	}
}
