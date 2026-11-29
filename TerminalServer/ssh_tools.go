package main

import (
	"errors"
	"sync"
	"time"

	"ibudo-remote/sshclient"
)

type sshToolBridge struct {
	mu         sync.Mutex
	address    sshclient.ToolSessionAddress
	snapshot   *sshclient.ToolSnapshot
	receivedAt time.Time
	closed     bool
}

type sshToolRead struct {
	Snapshot                *sshclient.ToolSnapshot `json:"snapshot,omitempty"`
	SnapshotReceivedAt      *int64                  `json:"snapshotReceivedAt,omitempty"`
	SnapshotAgeMilliseconds *int64                  `json:"snapshotAgeMilliseconds,omitempty"`
}

func (b *sshToolBridge) close() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.closed = true
	b.snapshot = nil
}

func (b *sshToolBridge) acceptSnapshot(frame sshclient.Frame) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.closed {
		return errors.New("helper_unavailable")
	}
	snapshot, err := sshclient.DecodeToolSnapshot(frame)
	if err != nil || snapshot.Address != b.address {
		return errors.New("invalid_tool_message")
	}
	if b.snapshot == nil || snapshot.Revision > b.snapshot.Revision {
		b.snapshot = &snapshot
		b.receivedAt = time.Now()
	}
	return nil
}

func (b *sshToolBridge) replyToEditorRequest(frame sshclient.Frame, perform func(sshclient.ToolRequest) string, reply func(string, string) error) error {
	b.mu.Lock()
	closed := b.closed
	b.mu.Unlock()
	if closed {
		return reply(frame.RequestID, "helper_unavailable")
	}
	request, err := sshclient.DecodeToolEditorRequest(frame)
	if err != nil || request.Address.SessionAddress != b.address || request.Address.ToolKind != "nvim" {
		return reply(frame.RequestID, "invalid_tool_message")
	}
	if request.Comment != nil && (request.CWD == nil || !commentPathWithinRoot(request.Comment.Path, *request.CWD)) {
		return reply(frame.RequestID, "stale_tool_context")
	}
	if request.Method == sshclient.ToolOpenInIbudoMethod {
		// The preview can read from this connection before replying to the claim.
		go func() { _ = reply(frame.RequestID, perform(request)) }()
		return nil
	}
	return reply(frame.RequestID, perform(request))
}

func (b *sshToolBridge) read() (sshToolRead, string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.closed {
		return sshToolRead{}, "helper_unavailable"
	}
	result := sshToolRead{Snapshot: b.snapshot}
	if b.snapshot != nil {
		received := b.receivedAt.UnixMilli()
		age := time.Since(b.receivedAt).Milliseconds()
		result.SnapshotReceivedAt = &received
		result.SnapshotAgeMilliseconds = &age
	}
	return result, ""
}
