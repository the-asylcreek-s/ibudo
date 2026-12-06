package main

import (
	"bytes"
	"cmp"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	"slices"
	"time"
)

// The server is the only writer of an SSH pane's connection resource and state.
// Both live in the row's sshTerminalContext, so every Mac sees them on the
// session stream and an app's whole-session replace cannot remove or roll them
// back (replace keeps both keys).
//
// Every connection change wakes one writer. It copies what changed under
// owner.mu, writes it in one session transaction and records one batch.

var sshServerKeys = []string{"serverResource", "connection"}

// The only error values a row may carry: closed constants, never free text.
var sshRowErrors = []string{"launch_failed", "process_exited", "server_restarted", "state_persistence_failed"}

// sshRowConnection is the row's `connection` value.
type sshRowConnection struct {
	Error    string             `json:"error,omitempty"`
	ExitCode *int               `json:"exitCode,omitempty"`
	State    sshConnectionState `json:"state"`
}

// sshRowProjection is what a row shows of a connection. Milestones, helper
// snapshots and timestamps are not in it, so they never cause a batch. It is
// comparable so the writer can tell what changed.
type sshRowProjection struct {
	state      sshConnectionState
	exitCode   int
	hasExit    bool
	err        string
	generation string
}

// rowProjection folds starting into accepted. A disconnecting connection has no
// projection: its row keeps the state it had until the process exits.
func (s *sshConnectionSnapshot) rowProjection() (sshRowProjection, bool) {
	p := sshRowProjection{state: s.State, generation: s.Resource.Generation}
	switch s.State {
	case sshDisconnecting:
		return p, false
	case sshStarting:
		p.state = sshAccepted
	}
	if slices.Contains(sshRowErrors, s.Error) {
		p.err = s.Error
	}
	if s.ExitCode != nil {
		p.exitCode, p.hasExit = *s.ExitCode, true
	}
	return p, true
}

func (p sshRowProjection) connection() sshRowConnection {
	c := sshRowConnection{Error: p.err, State: p.state}
	if p.hasExit {
		c.ExitCode = &p.exitCode
	}
	return c
}

// setSSHConnection writes the two server-owned keys into a pane payload and
// keeps every other value's bytes.
func setSSHConnection(payload string, resource sshConnectionResource, connection sshRowConnection) (string, error) {
	return editSSHContext(payload, func(fields map[string]json.RawMessage) (bool, error) {
		var err error
		if fields["serverResource"], err = encodeJSON(resource); err != nil {
			return false, err
		}
		fields["connection"], err = encodeJSON(connection)
		return true, err
	})
}

// editSSHContext edits the keys of a pane payload's sshTerminalContext. The
// payload is returned as it was when edit reports no change.
func editSSHContext(payload string, edit func(map[string]json.RawMessage) (bool, error)) (string, error) {
	var fields map[string]json.RawMessage
	if json.Unmarshal([]byte(payload), &fields) != nil || fields == nil {
		return "", errPanePayloadNotObject
	}
	var fieldsOfContext map[string]json.RawMessage
	if raw, ok := fields["sshTerminalContext"]; ok && (json.Unmarshal(raw, &fieldsOfContext) != nil || fieldsOfContext == nil) {
		return "", errPanePayloadNotObject
	}
	if fieldsOfContext == nil {
		fieldsOfContext = map[string]json.RawMessage{}
	}
	if changed, err := edit(fieldsOfContext); err != nil || !changed {
		return payload, err
	}
	var err error
	if fields["sshTerminalContext"], err = encodeJSON(fieldsOfContext); err != nil {
		return "", err
	}
	encoded, err := encodeJSON(fields)
	return string(encoded), err
}

// keepSSHServerKeys is a whole-session replace's rule for the keys the server
// owns: an SSH pane that exists before and after keeps its stored values, a new
// one gets none, and whatever the app sent for them is ignored.
func keepSSHServerKeys(previous, next []sessionPaneTab) []sessionPaneTab {
	stored := make(map[string]string, len(previous))
	for _, pane := range previous {
		if pane.Kind == "sshTerminal" {
			stored[pane.ID] = pane.Payload
		}
	}
	kept := slices.Clone(next)
	for i, pane := range kept {
		if pane.Kind != "sshTerminal" {
			continue
		}
		var old struct {
			Context map[string]json.RawMessage `json:"sshTerminalContext"`
		}
		if json.Unmarshal([]byte(stored[pane.ID]), &old) != nil && stored[pane.ID] != "" {
			continue
		}
		payload, err := editSSHContext(pane.Payload, func(fields map[string]json.RawMessage) (bool, error) {
			changed := false
			for _, key := range sshServerKeys {
				value, want := old.Context[key]
				if have, ok := fields[key]; ok != want || !bytes.Equal(have, value) {
					changed = true
				}
				if want {
					fields[key] = value
				} else {
					delete(fields, key)
				}
			}
			return changed, nil
		})
		if err == nil && payload != pane.Payload {
			kept[i].Payload = payload
		}
	}
	return kept
}

// wakeSSHRows asks the writer for a pass. It takes no lock, so a connection
// change can call it under owner.mu.
func (h *hostServices) wakeSSHRows() {
	select {
	case h.sshRowWake <- struct{}{}:
	default:
	}
}

// runSSHRowWriter is the one goroutine that writes connection state to rows.
func (h *hostServices) runSSHRowWriter(ctx context.Context) {
	var retry <-chan time.Time
	for {
		select {
		case <-ctx.Done():
			return
		case <-h.sshRowWake:
		case <-retry:
		}
		retry = nil
		if code := h.writeSSHRows(ctx); code != "" && ctx.Err() == nil {
			log.Printf("ssh row writer: %s", code)
			retry = time.After(time.Second)
		}
	}
}

// writeSSHRowsAtStartup runs before the server listens, so every row shows the
// connections the restart lost before any stream snapshot, and rows without a
// connection resource get theirs.
func (h *hostServices) writeSSHRowsAtStartup(ctx context.Context) {
	if code := h.writeSSHRows(ctx); code != "" {
		log.Printf("ssh row startup write: %s", code)
		h.wakeSSHRows() // the writer goroutine retries
	}
}

type sshRowCopy struct {
	c          *sshConnection
	paneID     string
	resource   sshConnectionResource
	projection sshRowProjection
}

// dirtySSHRows copies every open, bound connection whose row is out of date.
// When collectKnown is true, it also returns the set of connection IDs the
// owner currently knows.
func (s *server) dirtySSHRows(collectKnown bool) ([]sshRowCopy, map[string]struct{}) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var dirty []sshRowCopy
	var known map[string]struct{}
	if collectKnown {
		known = make(map[string]struct{}, len(s.sshConnections))
	}
	for id, c := range s.sshConnections {
		if collectKnown {
			known[id] = struct{}{}
		}
		snapshot := c.snapshot
		if snapshot.Closed || snapshot.PaneID == "" {
			continue
		}
		if p, ok := snapshot.rowProjection(); ok && p != c.rowWritten {
			dirty = append(dirty, sshRowCopy{c, snapshot.PaneID, snapshot.Resource, p})
		}
	}
	slices.SortFunc(dirty, func(a, b sshRowCopy) int { return cmp.Compare(a.paneID, b.paneID) })
	return dirty, known
}

func sshPaneRowState(payload string) (*sshConnectionResource, *sshRowConnection) {
	var row struct {
		Context struct {
			ServerResource *sshConnectionResource `json:"serverResource"`
			Connection     *sshRowConnection      `json:"connection"`
		} `json:"sshTerminalContext"`
	}
	if json.Unmarshal([]byte(payload), &row) != nil {
		return nil, nil
	}
	return row.Context.ServerResource, row.Context.Connection
}

func sweepOrphanSSHRows(ctx context.Context, tx *sql.Tx, known map[string]struct{}, now time.Time) ([]sessionPaneTab, error) {
	rows, err := tx.QueryContext(ctx,
		"SELECT id, workspace_tab_id, position, kind, payload, updated_at FROM session_pane_tabs WHERE kind = 'sshTerminal' ORDER BY id")
	if err != nil {
		return nil, err
	}
	var panes []sessionPaneTab
	for rows.Next() {
		var pane sessionPaneTab
		if err := rows.Scan(&pane.ID, &pane.WorkspaceTabID, &pane.Position, &pane.Kind, &pane.Payload, &pane.UpdatedAt); err != nil {
			rows.Close()
			return nil, err
		}
		panes = append(panes, pane)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return nil, err
	}
	rows.Close()

	var upserts []sessionPaneTab
	for _, pane := range panes {
		resource, connection := sshPaneRowState(pane.Payload)
		if resource == nil {
			continue
		}
		if _, ok := known[resource.ConnectionID]; ok {
			continue
		}
		if connection != nil {
			switch connection.State {
			case sshFailed, sshLost, sshDisconnected:
				continue
			}
		}
		payload, err := editSSHContext(pane.Payload, func(fields map[string]json.RawMessage) (bool, error) {
			var err error
			fields["connection"], err = encodeJSON(sshRowConnection{State: sshLost, Error: "server_restarted"})
			return true, err
		})
		if err != nil || payload == pane.Payload {
			continue
		}
		pane.Payload, pane.UpdatedAt = payload, activityTimestamp(now)
		if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET payload = ?, updated_at = ? WHERE id = ?",
			pane.Payload, pane.UpdatedAt, pane.ID); err != nil {
			return nil, err
		}
		upserts = append(upserts, pane)
	}
	return upserts, nil
}

// writeSSHRows brings the rows up to date in one batch. The code is empty on
// success. It takes sessionMu, then owner.mu only to copy and to mark rows
// written, never inside the transaction.
func (h *hostServices) writeSSHRows(ctx context.Context) string {
	if h.owner == nil || h.storage == nil || h.storage.startupFailure() != nil {
		return ""
	}
	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	sweepOrphans := !h.sshRowStartupSweepDone
	dirty, known := h.owner.dirtySSHRows(sweepOrphans)
	if len(dirty) == 0 && !sweepOrphans {
		return ""
	}
	var written []sshRowCopy
	_, _, _, err := h.commitSession(ctx, false, func(tx *sql.Tx, now time.Time) (*sessionEffect, error) {
		var upserts []sessionPaneTab
		for _, row := range dirty {
			pane, err := readSessionPane(ctx, tx, row.paneID)
			var refusal sessionRefusal
			if errors.As(err, &refusal) {
				continue
			}
			if err != nil {
				return nil, err
			}
			// A row bound to another connection is that connection's to write.
			if resource := sshPaneResource(pane.Payload); pane.Kind != "sshTerminal" ||
				(resource != nil && resource.ConnectionID != row.resource.ConnectionID) {
				continue
			}
			payload, err := setSSHConnection(pane.Payload, row.resource, row.projection.connection())
			if err != nil {
				continue // a payload that is not an object is not ours to repair
			}
			written = append(written, row)
			if payload == pane.Payload {
				continue
			}
			pane.Payload, pane.UpdatedAt = payload, activityTimestamp(now)
			if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET payload = ?, updated_at = ? WHERE id = ?",
				pane.Payload, pane.UpdatedAt, pane.ID); err != nil {
				return nil, err
			}
			upserts = append(upserts, pane)
		}
		if sweepOrphans {
			orphanUpserts, err := sweepOrphanSSHRows(ctx, tx, known, now)
			if err != nil {
				return nil, err
			}
			upserts = append(upserts, orphanUpserts...)
		}
		if len(upserts) == 0 {
			return nil, nil
		}
		return &sessionEffect{upserts: sessionSnapshot{PaneTabs: upserts}}, nil
	})
	if err != nil {
		return sessionCommandFailureCode(err)
	}
	if sweepOrphans {
		h.sshRowStartupSweepDone = true
	}
	// What was copied is what was written: a change since the copy stays dirty.
	h.owner.mu.Lock()
	defer h.owner.mu.Unlock()
	for _, row := range written {
		row.c.rowWritten = row.projection
	}
	return ""
}
