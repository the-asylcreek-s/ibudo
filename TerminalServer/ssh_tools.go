package main

import (
	"errors"
	"sync"
	"time"

	"ibudo-remote/sshclient"
)

type sshToolComment struct {
	frame   sshclient.Frame
	owner   string
	expires time.Time
}

type sshToolBridge struct {
	mu         sync.Mutex
	client     *sshclient.Client
	address    sshclient.ToolSessionAddress
	snapshot   *sshclient.ToolSnapshot
	receivedAt time.Time
	comments   map[string]*sshToolComment
	bytes      int
	closed     bool
}

type sshToolRead struct {
	Snapshot                *sshclient.ToolSnapshot `json:"snapshot,omitempty"`
	Comments                []string                `json:"comments"`
	SnapshotReceivedAt      *int64                  `json:"snapshotReceivedAt,omitempty"`
	SnapshotAgeMilliseconds *int64                  `json:"snapshotAgeMilliseconds,omitempty"`
}

func newSSHToolBridge(client *sshclient.Client, address sshclient.ToolSessionAddress) *sshToolBridge {
	return &sshToolBridge{client: client, address: address, comments: map[string]*sshToolComment{}}
}

func (b *sshToolBridge) close() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.closed = true
	b.snapshot = nil
	for id := range b.comments {
		b.client.AbandonTool(id)
	}
	b.comments = map[string]*sshToolComment{}
	b.bytes = 0
}

func (b *sshToolBridge) expireLocked(now time.Time) {
	for id, comment := range b.comments {
		if !now.Before(comment.expires) {
			b.bytes -= len(comment.frame.Payload)
			delete(b.comments, id)
			b.client.AbandonTool(id)
		}
	}
}

func (b *sshToolBridge) accept(frame sshclient.Frame) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.closed {
		return errors.New("helper_unavailable")
	}
	b.expireLocked(time.Now())
	switch frame.MessageKind {
	case "event":
		snapshot, err := sshclient.DecodeToolSnapshot(frame)
		if err != nil || snapshot.Address != b.address {
			return errors.New("invalid_tool_message")
		}
		if b.snapshot != nil && snapshot.Revision <= b.snapshot.Revision {
			return nil
		}
		b.snapshot = &snapshot
		b.receivedAt = time.Now()
	case "request":
		request, err := sshclient.DecodeToolComment(frame)
		if err != nil || request.Address.SessionAddress != b.address {
			return errors.New("invalid_tool_message")
		}
		if len(b.comments) >= 8 || b.bytes+len(frame.Payload) > 4*1024*1024 {
			return errors.New("tool_busy")
		}
		if b.comments[frame.RequestID] != nil {
			return errors.New("duplicate_request")
		}
		comment := &sshToolComment{frame: frame, expires: time.Now().Add(5 * time.Second)}
		b.comments[frame.RequestID] = comment
		b.bytes += len(frame.Payload)
		time.AfterFunc(5*time.Second, func() { b.mu.Lock(); b.expireLocked(time.Now()); b.mu.Unlock() })
	case "cancellation":
		if comment := b.comments[frame.RequestID]; comment != nil {
			b.bytes -= len(comment.frame.Payload)
			delete(b.comments, frame.RequestID)
		}
	default:
		return errors.New("invalid_tool_message")
	}
	return nil
}

func (b *sshToolBridge) read() (sshToolRead, string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.closed {
		return sshToolRead{}, "helper_unavailable"
	}
	b.expireLocked(time.Now())
	result := sshToolRead{Snapshot: b.snapshot, Comments: []string{}}
	if b.snapshot != nil {
		received := b.receivedAt.UnixMilli()
		age := time.Since(b.receivedAt).Milliseconds()
		result.SnapshotReceivedAt = &received
		result.SnapshotAgeMilliseconds = &age
	}
	for id, comment := range b.comments {
		if comment.owner == "" {
			result.Comments = append(result.Comments, id)
		}
	}
	return result, ""
}

type sshToolClaim struct {
	sshclient.Frame
	ExpiresAt             int64 `json:"expiresAt"`
	RemainingMilliseconds int64 `json:"remainingMilliseconds"`
}

// A claim never transfers between viewers. Losing the claiming viewer can lose
// a comment, but cannot deliver that comment twice to different local panes.
func (b *sshToolBridge) claim(id, owner string) (sshToolClaim, string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if owner == "" || len(owner) > 128 {
		return sshToolClaim{}, "invalid_request"
	}
	if b.closed {
		return sshToolClaim{}, "helper_unavailable"
	}
	b.expireLocked(time.Now())
	comment := b.comments[id]
	if comment == nil {
		return sshToolClaim{}, "missing_operation"
	}
	if comment.owner != "" && comment.owner != owner {
		return sshToolClaim{}, "already_claimed"
	}
	comment.owner = owner
	return sshToolClaim{Frame: comment.frame, ExpiresAt: comment.expires.UnixMilli(), RemainingMilliseconds: time.Until(comment.expires).Milliseconds()}, ""
}

func (b *sshToolBridge) reply(id, owner, rejection string) string {
	b.mu.Lock()
	if b.closed {
		b.mu.Unlock()
		return "helper_unavailable"
	}
	b.expireLocked(time.Now())
	comment := b.comments[id]
	if comment == nil || comment.owner == "" || comment.owner != owner {
		b.mu.Unlock()
		return "missing_operation"
	}
	if len(rejection) > 128 {
		b.mu.Unlock()
		return "invalid_request"
	}
	delete(b.comments, id)
	b.bytes -= len(comment.frame.Payload)
	b.mu.Unlock()
	if err := b.client.ReplyTool(id, rejection); err != nil {
		return "unconfirmed"
	}
	return ""
}
