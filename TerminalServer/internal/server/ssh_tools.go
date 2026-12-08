package server

import (
	"errors"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
)

type sshToolBridge struct {
	mu          sync.Mutex
	address     sshclient.ToolSessionAddress
	snapshot    *sshclient.ToolSnapshot
	receivedAt  time.Time
	closed      bool
	tmuxCovered atomic.Bool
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
	b.tmuxCovered.Store(false)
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
		// The file check reads over this connection, so it cannot run on the read loop.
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

// An authenticated primary helper may report notifications only for its live
// connection and helper session. Hold the server lock through recording so a
// replacement cannot claim the terminal between validation and the write.
func (b *sshToolBridge) accept(s *server, c *sshConnection, h *sshHelperSession, frame sshclient.Frame) error {
	switch {
	case strings.HasPrefix(frame.RequestID, sshclient.TmuxNotificationPrefix),
		strings.HasPrefix(frame.RequestID, sshclient.TmuxNotificationCoveragePrefix):
		s.mu.Lock()
		defer s.mu.Unlock()
		resource := c.snapshot.Resource
		if s.sshConnections[resource.ConnectionID] != c || c.helper != h || c.snapshot.State != sshConnected || c.snapshot.Helper == nil ||
			c.snapshot.Helper.State != "ready" || c.snapshot.Helper.SessionID != b.address.RemoteCapabilitySessionID ||
			resource.Generation != b.address.ConnectionGeneration {
			return errors.New("stale_tool_identity")
		}
		t := s.terminals[resource.TerminalID]
		if t == nil || t.managed == nil || *t.managed != (managedTerminalReference{resource.ConnectionID, resource.Generation}) || t.remoteTmuxNotifications.Load() != b {
			return errors.New("stale_tool_identity")
		}
		b.mu.Lock()
		defer b.mu.Unlock()
		if b.closed {
			return errors.New("helper_unavailable")
		}
		if strings.HasPrefix(frame.RequestID, sshclient.TmuxNotificationCoveragePrefix) {
			event, err := sshclient.DecodeTmuxNotificationCoverage(frame)
			if err != nil || event.Address != b.address {
				return errors.New("invalid_tool_message")
			}
			b.tmuxCovered.Store(event.Covered)
			return nil
		}
		event, err := sshclient.DecodeTmuxNotification(frame)
		if err != nil || event.Address != b.address || !b.tmuxCovered.Load() {
			return errors.New("invalid_tool_message")
		}
		id := activity.OwnerEventID("notification", t.id, event.OccurrenceID)
		s.recordTerminalNotificationWithID(t, id, event.Title, event.Body, map[string]any{
			"tmux_pane_id": event.TmuxPaneID, "active": event.Active,
		})
		return nil
	default:
		if err := b.acceptSnapshot(frame); err != nil {
			return err
		}
		if s.host != nil {
			s.host.invalidate(hostapi.DomainSSHConnections)
		}
		return nil
	}
}
