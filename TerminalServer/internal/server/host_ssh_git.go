package server

import (
	"context"
	"encoding/json"
	"strings"

	"ibudo-remote/sshclient"

	"ibudo-terminal-server/internal/git"
	"ibudo-terminal-server/internal/hostapi"
)

type sshGitCapabilities struct {
	Capabilities []sshclient.Capability `json:"capabilities"`
}

func (h *hostServices) executeSSHGit(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	var request struct {
		ConnectionID string      `json:"connectionID"`
		Generation   string      `json:"generation"`
		SessionID    string      `json:"sessionID"`
		Operation    git.Request `json:"operation"`
	}
	if hostapi.Decode(payload, &request) != nil || request.SessionID == "" {
		return nil, "invalid_request"
	}
	if h.owner == nil {
		return nil, "unavailable"
	}
	s := h.owner
	s.mu.Lock()
	c := s.sshConnections[request.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != request.Generation {
		s.mu.Unlock()
		return nil, "stale_generation"
	}
	git := c.git
	// Retained receipts stay queryable after helper loss/disconnect. Starting new
	// work still requires the exact live helper session.
	readReceipt := method == "ssh.git.command.status" || method == "ssh.git.command.page" || method == "ssh.git.command.ack" || method == "ssh.git.command.cancel" || method == "ssh.git.lease.release"
	if c.gitSessionID != request.SessionID {
		git = c.retiredGit[request.SessionID]
		if !readReceipt || git == nil {
			s.mu.Unlock()
			return nil, "stale_generation"
		}
	}
	if git == nil || (!readReceipt && (c.snapshot.State != sshConnected || c.snapshot.Helper == nil || c.snapshot.Helper.State != "ready")) {
		s.mu.Unlock()
		return nil, "helper_unavailable"
	}
	if method == "ssh.git.capabilities" && c.snapshot.Helper.SessionID != request.SessionID {
		s.mu.Unlock()
		return nil, "stale_generation"
	}
	s.mu.Unlock()
	if method == "ssh.git.capabilities" {
		remote, ok := git.Executor.(*sshRemoteGit)
		if !ok {
			return nil, "helper_unavailable"
		}
		client, _, err := remote.connection()
		if err != nil {
			return nil, "helper_unavailable"
		}
		// Lazy negotiation can outlive helper replacement or disconnect.
		s.mu.Lock()
		current := s.sshConnections[request.ConnectionID]
		valid := current == c && c.git == git && c.gitSessionID == request.SessionID &&
			c.snapshot.Resource.Generation == request.Generation && c.snapshot.State == sshConnected &&
			c.snapshot.Helper != nil && c.snapshot.Helper.State == "ready" && c.snapshot.Helper.SessionID == request.SessionID
		s.mu.Unlock()
		if !valid {
			return nil, "stale_generation"
		}
		return sshGitCapabilities{Capabilities: client.Capabilities()}, ""
	}
	operation, _ := json.Marshal(request.Operation)
	return git.Execute(ctx, strings.TrimPrefix(method, "ssh."), operation, false)
}
