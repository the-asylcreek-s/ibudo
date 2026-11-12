package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"time"
)

func (h *hostServices) executeSSHConnections(ctx context.Context, method string, payload json.RawMessage) (any, string) {
	if h.owner == nil {
		return nil, "unavailable"
	}
	if method == "ssh.connect" {
		return h.connectSSH(ctx, payload)
	}
	if method == "ssh.connections.operation" {
		var request struct {
			OperationID string `json:"operationID"`
		}
		if decodeSSHRequest(payload, &request) != nil || !sshUUID(request.OperationID) {
			return nil, "invalid_request"
		}
		h.owner.mu.Lock()
		defer h.owner.mu.Unlock()
		for _, snapshot := range h.owner.managedLedger {
			if snapshot.Resource.OperationID == request.OperationID {
				return *snapshot, ""
			}
		}
		return nil, "missing_connection"
	}
	var ref managedTerminalReference
	if decodeSSHRequest(payload, &ref) != nil || !sshUUID(ref.ConnectionID) || !sshUUID(ref.Generation) {
		return nil, "invalid_request"
	}
	s := h.owner
	s.mu.Lock()
	defer s.mu.Unlock()
	c := s.sshConnections[ref.ConnectionID]
	if c == nil {
		return nil, "missing_connection"
	}
	if c.snapshot.Resource.Generation != ref.Generation {
		return nil, "stale_generation"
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

func (h *hostServices) connectSSH(ctx context.Context, payload json.RawMessage, operationIDs ...string) (any, string) {
	var request struct {
		ProfileID        string `json:"profileID"`
		ExpectedRevision uint64 `json:"expectedRevision"`
		Cols             int    `json:"cols,omitempty"`
		Rows             int    `json:"rows,omitempty"`
	}
	if decodeSSHRequest(payload, &request) != nil || !sshUUID(request.ProfileID) || request.ExpectedRevision == 0 {
		return nil, "invalid_request"
	}
	if h.storage == nil {
		return nil, "storage_bootstrap_required"
	}
	var profile sshProfile
	err := h.storage.withDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		defer tx.Rollback()
		stored, err := readSSHProfile(ctx, tx, request.ProfileID)
		if err != nil {
			return err
		}
		if stored == nil {
			return errors.New("missing_profile")
		}
		if stored.Valid == nil {
			return errors.New("invalid_profile")
		}
		profile = stored.Valid.Value
		if profile.Revision != request.ExpectedRevision {
			return errors.New("stale_revision")
		}
		// Usage metadata does not change the editable profile revision.
		now := float64(time.Now().UnixMilli()) / 1000
		if _, err = tx.ExecContext(ctx, "UPDATE ssh_profiles SET last_launch_attempt_at = CASE WHEN last_launch_attempt_at IS NULL OR last_launch_attempt_at < ? THEN ? ELSE last_launch_attempt_at END WHERE id = ?", now, now, profile.ID); err != nil {
			return err
		}
		return tx.Commit()
	})
	if err != nil {
		switch err.Error() {
		case "missing_profile", "invalid_profile", "stale_revision":
			return nil, err.Error()
		}
		if errors.Is(err, errStorageBootstrapRequired) {
			return nil, "storage_bootstrap_required"
		}
		return nil, "storage_unavailable"
	}
	connectionID, err := sshNewUUID()
	if err != nil {
		return nil, "unavailable"
	}
	generation, err := sshNewUUID()
	if err != nil {
		return nil, "unavailable"
	}
	terminalID := "ssh-" + connectionID
	snapshot := &sshConnectionSnapshot{Resource: sshConnectionResource{Owner: h.identity, ConnectionID: connectionID, Generation: generation, TerminalID: terminalID, ProfileID: profile.ID, ProfileRevision: profile.Revision}, State: sshAccepted}
	if len(operationIDs) == 1 {
		snapshot.Resource.OperationID = operationIDs[0]
	}
	c := &sshConnection{snapshot: snapshot, profile: profile}
	s := h.owner
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.sshConnections == nil {
		s.sshConnections = make(map[string]*sshConnection)
	}
	if s.managedLedger == nil {
		s.managedLedger = make(map[string]*sshConnectionSnapshot)
	}
	s.managedLedger[terminalID] = snapshot
	if err := s.remember(terminalID); err != nil {
		delete(s.managedLedger, terminalID)
		return nil, "state_persistence_failed"
	}
	s.sshConnections[connectionID] = c
	s.recordSSHConnectionOwnerEvent(c)
	h.invalidate()
	cols, rows := dimensions(request.Cols, request.Rows)
	go s.launchSSHConnection(c, cols, rows)
	return *snapshot, ""
}
