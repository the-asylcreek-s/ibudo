package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"slices"
	"strings"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

func (h *hostServices) executeSSHConnections(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	result, code, _ := h.executeSSHConnectionsDetailed(ctx, method, payload)
	return result, code
}

// The detail names the offending field of an invalid_request, never its value.
func (h *hostServices) executeSSHConnectionsDetailed(ctx context.Context, method string, payload json.RawMessage) (any, string, string) {
	if h.owner == nil {
		return nil, "unavailable", ""
	}
	invalid := func(err error) (any, string, string) { return nil, "invalid_request", hostapi.RequestErrorDetail(err) }
	if method == "ssh.connections.list" {
		var request struct{}
		if err := hostapi.Decode(payload, &request); err != nil {
			return invalid(err)
		}
		return h.owner.listSSHConnections(), "", ""
	}
	if method == "ssh.connections.operation" {
		var request struct {
			OperationID string `json:"operationID"`
		}
		if err := hostapi.Decode(payload, &request); err != nil {
			return invalid(err)
		}
		if err := hostapi.UUIDFieldProblem("operationID", request.OperationID); err != nil {
			return invalid(err)
		}
		h.owner.mu.Lock()
		defer h.owner.mu.Unlock()
		for _, snapshot := range h.owner.managedLedger {
			if snapshot.Resource.OperationID == request.OperationID {
				return *snapshot, "", ""
			}
		}
		return nil, "missing_connection", ""
	}
	var ref managedTerminalReference
	if err := hostapi.Decode(payload, &ref); err != nil {
		return invalid(err)
	}
	if err := hostapi.UUIDFieldProblem("connectionID", ref.ConnectionID); err != nil {
		return invalid(err)
	}
	if err := hostapi.UUIDFieldProblem("generation", ref.Generation); err != nil {
		return invalid(err)
	}
	if method == "ssh.close" || method == "ssh.disconnect" {
		h.owner.mu.Lock()
		c := h.owner.sshConnections[ref.ConnectionID]
		bound := c != nil && c.snapshot.PaneID != ""
		h.owner.mu.Unlock()
		if bound {
			return nil, "session_removal_required", ""
		}
	}
	result, code := h.owner.applySSHConnectionMethod(method, ref, runSSHHelper)
	return result, code, ""
}

func (s *server) applySSHConnectionMethod(method string, ref managedTerminalReference, run sshPasteRun) (any, string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	c := s.sshConnections[ref.ConnectionID]
	if c == nil || c.snapshot.Resource.Generation != ref.Generation || (method != "ssh.close" && method != "ssh.disconnect") {
		return s.applySSHConnectionMethodLocked(method, ref)
	}
	if done := c.pasteCleanupDone; done != nil {
		s.mu.Unlock()
		<-done
		s.mu.Lock()
		return s.applySSHConnectionMethodLocked(method, ref)
	}

	switch c.snapshot.State {
	case sshStarting, sshAuthenticating, sshConnected:
		paths := c.takeSSHPastePathsLocked()
		if len(paths) == 0 {
			break
		}
		// Keep the pane's SSH master alive until remote cleanup returns.
		done := make(chan struct{})
		c.pasteCleanupDone = done
		profile, directory := c.profile, c.directory
		s.mu.Unlock()
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		_, _ = run(ctx, profile, directory, "rm -rf -- "+strings.Join(paths, " "), nil)
		cancel()
		s.mu.Lock()
		defer func() {
			c.pasteCleanupDone = nil
			close(done)
		}()
	}
	return s.applySSHConnectionMethodLocked(method, ref)
}

// Requires s.mu.
func (s *server) applySSHConnectionMethodLocked(method string, ref managedTerminalReference) (any, string) {
	c := s.sshConnections[ref.ConnectionID]
	if c == nil {
		return nil, "missing_connection"
	}
	if c.snapshot.Resource.Generation != ref.Generation {
		return nil, "stale_generation"
	}
	if method == "ssh.retry_remote_helper" {
		if c.snapshot.Closed || c.snapshot.PaneID == "" || c.snapshot.State != sshConnected ||
			c.startHelpers == nil || c.snapshot.Helper == nil {
			return nil, "helper_unavailable"
		}
		if c.snapshot.Helper.State == "unavailable" {
			pending := *c.snapshot.Helper
			pending.State, pending.Diagnostic = "bootstrapping", ""
			s.publishSSHHelperLocked(c, pending)
			go c.startHelpers()
		}
		return *c.snapshot, ""
	}
	if method == "ssh.disconnect" || method == "ssh.close" {
		switch c.snapshot.State {
		case sshAccepted:
			c.snapshot.State, c.snapshot.EndedAt = sshDisconnected, time.Now().UnixMilli()
			s.sshChangedLocked(c)
		case sshStarting, sshAuthenticating, sshConnected:
			c.snapshot.State = sshDisconnecting
			if c.cancel != nil {
				c.cancel()
			}
			if t := s.terminals[c.snapshot.Resource.TerminalID]; t != nil {
				t.mu.Lock()
				t.terminate()
				t.mu.Unlock()
			}
			s.sshChangedLocked(c)
		}
		if method == "ssh.close" {
			c.snapshot.Closed = true
			delete(s.terminalMetadata, c.snapshot.Resource.TerminalID)
			delete(s.programStatus, c.snapshot.Resource.TerminalID)
			if t := s.terminals[c.snapshot.Resource.TerminalID]; t != nil {
				delete(s.terminals, t.id)
				t.mu.Lock()
				t.closed = true
				t.release()
				t.mu.Unlock()
			}
			s.sshChangedLocked(c)
		}
	} else if method != "ssh.connections.read" {
		return nil, "unsupported_method"
	}
	return *c.snapshot, ""
}

// Closed connections have released their terminal and accept no further
// operation, so listing them would only grow the reply for the owner's lifetime.
func (s *server) listSSHConnections() sshConnectionList {
	s.mu.Lock()
	defer s.mu.Unlock()
	list := sshConnectionList{Connections: []sshConnectionSnapshot{}}
	for _, c := range s.sshConnections {
		if !c.snapshot.Closed {
			list.Connections = append(list.Connections, *c.snapshot)
		}
	}
	slices.SortFunc(list.Connections, func(a, b sshConnectionSnapshot) int {
		return strings.Compare(a.Resource.ConnectionID, b.Resource.ConnectionID)
	})
	return list
}

type sshConnectionList struct {
	Connections []sshConnectionSnapshot `json:"connections"`
}

// recordSSHLaunchAttempt stamps the profile. Usage metadata does not change the
// editable profile revision.
func recordSSHLaunchAttempt(ctx context.Context, tx *sql.Tx, profileID string, at time.Time) error {
	now := float64(at.UnixMilli()) / 1000
	_, err := tx.ExecContext(ctx, "UPDATE ssh_profiles SET last_launch_attempt_at = CASE WHEN last_launch_attempt_at IS NULL OR last_launch_attempt_at < ? THEN ? ELSE last_launch_attempt_at END WHERE id = ?", now, now, profileID)
	return err
}

// registerSSHConnectionLocked records the connection in the ledger, replaces
// the pane's current one if any, and starts the process. Requires sessionMu and
// h.owner.mu. The code is empty on success.
func (h *hostServices) registerSSHConnectionLocked(profile sshprofile.Profile, paneID string, resource sshConnectionResource,
	folder string, cols, rows int, current *sshConnection) (*sshConnectionSnapshot, string) {
	s := h.owner
	snapshot := &sshConnectionSnapshot{PaneID: paneID, Resource: resource, State: sshAccepted, StartupMilestones: []string{"connecting"}, Folder: folder}
	c := &sshConnection{snapshot: snapshot, profile: profile}
	if s.sshConnections == nil {
		s.sshConnections = make(map[string]*sshConnection)
	}
	if s.managedLedger == nil {
		s.managedLedger = make(map[string]*sshConnectionSnapshot)
	}
	terminalID := resource.TerminalID
	s.managedLedger[terminalID] = snapshot
	if current != nil {
		if report, ok := s.terminalMetadata[current.snapshot.Resource.TerminalID]; ok {
			s.terminalMetadata[terminalID] = report
		}
		s.carryProgramStatusLocked(current.snapshot.Resource.TerminalID, terminalID)
		current.snapshot.Closed = true
	}
	if err := s.remember(terminalID); err != nil {
		delete(s.managedLedger, terminalID)
		delete(s.terminalMetadata, terminalID)
		delete(s.programStatus, terminalID)
		if current != nil {
			current.snapshot.Closed = false
		}
		return nil, "state_persistence_failed"
	}
	s.sshConnections[resource.ConnectionID] = c
	if current != nil {
		old := current.snapshot.Resource
		s.applySSHConnectionMethodLocked("ssh.close", managedTerminalReference{old.ConnectionID, old.Generation})
	}
	s.recordSSHConnectionOwnerEvent(c)
	h.invalidate(hostapi.DomainSSHConnections)
	cols, rows = dimensions(cols, rows)
	go s.launchSSHConnection(c, cols, rows)
	return snapshot, ""
}

// Requires s.mu.
func (s *server) sshConnectionForPaneLocked(paneID string) *sshConnection {
	for _, c := range s.sshConnections {
		if c.snapshot.PaneID == paneID && !c.snapshot.Closed {
			return c
		}
	}
	return nil
}
