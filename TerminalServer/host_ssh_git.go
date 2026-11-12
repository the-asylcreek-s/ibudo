package main

import (
	"context"
	"encoding/json"
	"strings"
)

func (h *hostServices) executeSSHGit(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	var request struct {
		ConnectionID string         `json:"connectionID"`
		Generation   string         `json:"generation"`
		SessionID    string         `json:"sessionID"`
		Operation    hostGitRequest `json:"operation"`
	}
	if decodeSSHRequest(payload, &request) != nil || request.SessionID == "" {
		return nil, "invalid_request"
	}
	if h.owner == nil {
		return nil, "unavailable"
	}
	s := h.owner
	s.mu.Lock()
	c := s.sshConnections[request.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != request.Generation || c.gitSessionID != request.SessionID {
		s.mu.Unlock()
		return nil, "stale_generation"
	}
	git := c.git
	// Retained receipts stay queryable after helper loss/disconnect. Starting new
	// work still requires the exact live helper session.
	readReceipt := method == "ssh.git.command.status" || method == "ssh.git.command.page" || method == "ssh.git.command.ack" || method == "ssh.git.command.cancel" || method == "ssh.git.lease.release"
	if git == nil || (!readReceipt && (c.snapshot.State != sshConnected || c.snapshot.Helper == nil || c.snapshot.Helper.State != "ready")) {
		s.mu.Unlock()
		return nil, "helper_unavailable"
	}
	s.mu.Unlock()
	operation, _ := json.Marshal(request.Operation)
	return git.execute(ctx, strings.TrimPrefix(method, "ssh."), operation)
}
