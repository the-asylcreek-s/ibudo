package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"strings"
)

var errSessionConflict = errors.New("session_conflict")
var errSessionRemovalMismatch = errors.New("session_removal_mismatch")

type sessionReplaceRequest struct {
	ExpectedSessionRevision string               `json:"expectedSessionRevision"`
	Snapshot                sessionSnapshot      `json:"snapshot"`
	RemovedTerminalIDs      json.RawMessage      `json:"removedTerminalIDs,omitempty"`
	ExitActivity            []hostActivityRecord `json:"exitActivity,omitempty"`
}

type committedExitActivity struct {
	revision uint64
	records  []hostActivityRecord
}

// Requires owner.mu. Only exit outcomes for terminals removed by this commit can be forwarded.
func (s *server) committedExitRecords(previous, next sessionSnapshot, records []hostActivityRecord) []hostActivityRecord {
	if len(records) == 0 {
		return nil
	}
	retained := make(map[string]bool, len(next.PaneTabs))
	for _, pane := range next.PaneTabs {
		retained[pane.ID] = true
	}
	removed := make(map[string]sessionPaneTab)
	for _, pane := range previous.PaneTabs {
		if !retained[pane.ID] {
			removed[pane.ID] = pane
		}
	}
	var committed []hostActivityRecord
	seen := make(map[[2]string]bool)
	for _, record := range records {
		c := record.Context
		if c.PaneID == nil || c.WorkspaceTabID == nil || c.PaneKind == nil {
			continue
		}
		pane := removed[*c.PaneID]
		key := [2]string{pane.ID, record.EventType}
		if pane.ID == "" || pane.WorkspaceTabID != *c.WorkspaceTabID || pane.Kind != *c.PaneKind || seen[key] {
			continue
		}
		switch record.EventType {
		case "terminal.process_exit.closed_pane", "terminal.process_exit.closed_workspace_tab",
			"terminal.process_exit.replaced_pane", "terminal.process_exit.preserved_last_workspace_tab":
		default:
			continue
		}
		switch pane.Kind {
		case "terminal":
			if s.exitContexts[pane.ID] == nil || record.Category != "terminal" {
				continue
			}
		case "sshTerminal":
			connection := s.sshConnectionForPaneLocked(pane.ID)
			if connection == nil || !connection.snapshot.exitedCleanly() || record.Category != "ssh" {
				continue
			}
		default:
			continue
		}
		if !validOwnerActivityAppend(hostActivityAppend{hostActivityRecord: record, ProducerInstance: "session"}) {
			continue
		}
		seen[key] = true
		committed = append(committed, record)
	}
	return committed
}

func (r sessionReplaceRequest) expectedRemovals() (map[string]bool, bool) {
	if r.RemovedTerminalIDs == nil {
		return nil, true
	}
	var ids []string
	if err := json.Unmarshal(r.RemovedTerminalIDs, &ids); err != nil || ids == nil {
		return nil, false
	}
	removed := make(map[string]bool, len(ids))
	for _, id := range ids {
		if !validTerminalID(id) || removed[id] {
			return nil, false
		}
		removed[id] = true
	}
	return removed, true
}

// Requires owner.mu, so managed ownership cannot change between validation and fencing.
func (s *server) matchesSessionRemovals(previous, next sessionSnapshot, expected map[string]bool) bool {
	// A pane that keeps its ID but stops being a terminal no longer owns the shell.
	retained := make(map[string]bool, len(next.PaneTabs))
	for _, row := range next.PaneTabs {
		retained[row.ID] = row.Kind == "terminal"
	}
	count := 0
	for _, row := range previous.PaneTabs {
		id := row.ID
		if row.Kind != "terminal" || retained[id] || strings.HasPrefix(id, "ssh-") ||
			s.invalidManaged[id] || s.isManagedTerminalLocked(id) {
			continue
		}
		if !expected[id] {
			return false
		}
		count++
	}
	return count == len(expected)
}

// The session lock stays held through retirement, excluding connect and replay.
func (s *server) retireRemovedSSHBindingsLocked(previous, next []sessionPaneTab) []managedTerminalReference {
	retained := make(map[string]bool, len(next))
	for _, pane := range next {
		retained[pane.ID] = pane.Kind == "sshTerminal"
	}
	var removed []managedTerminalReference
	for _, pane := range previous {
		if pane.Kind == "sshTerminal" && !retained[pane.ID] {
			if c := s.sshConnectionForPaneLocked(pane.ID); c != nil {
				// Fence an accepted launch before releasing the owner lock.
				c.snapshot.Closed = true
				r := c.snapshot.Resource
				removed = append(removed, managedTerminalReference{r.ConnectionID, r.Generation})
			}
		}
	}
	return removed
}

type sessionRemovedTab struct {
	WorkspaceID string `json:"workspaceID"`
	TabID       string `json:"tabID"`
}

type sessionReplaceResult struct {
	SessionRevision string              `json:"sessionRevision"`
	RemovedTabs     []sessionRemovedTab `json:"removedTabs"`
}

type sessionPosition struct {
	parent string
	index  int
}

func validSessionChild(id string, parent string, position *int, ids map[string]string, positions map[sessionPosition]bool) bool {
	if id == "" || ids[id] != "" || position == nil || *position < 0 {
		return false
	}
	key := sessionPosition{parent, *position}
	if positions[key] {
		return false
	}
	ids[id] = parent
	positions[key] = true
	return true
}

func (s sessionSnapshot) valid() bool {
	if s.Windows == nil || s.Workspaces == nil || s.WorkspaceTabs == nil || s.PaneTabs == nil || s.LayoutSnapshots == nil {
		return false
	}
	windows := make(map[string]bool, len(s.Windows))
	for _, row := range s.Windows {
		if row.ID == "" || windows[row.ID] {
			return false
		}
		windows[row.ID] = true
	}
	workspaces := make(map[string]string, len(s.Workspaces))
	positions := make(map[sessionPosition]bool, len(s.Workspaces))
	for _, row := range s.Workspaces {
		if !windows[row.WindowID] || !validSessionChild(row.ID, row.WindowID, row.Position, workspaces, positions) {
			return false
		}
	}
	for _, row := range s.Windows {
		if workspaces[row.SelectedWorkspaceID] != row.ID {
			return false
		}
	}
	tabs := make(map[string]string, len(s.WorkspaceTabs))
	clear(positions)
	for _, row := range s.WorkspaceTabs {
		if !windows[row.WindowID] || workspaces[row.WorkspaceID] != row.WindowID ||
			!validSessionChild(row.ID, row.WorkspaceID, row.Position, tabs, positions) {
			return false
		}
	}
	panes := make(map[string]string, len(s.PaneTabs))
	clear(positions)
	for _, row := range s.PaneTabs {
		if tabs[row.WorkspaceTabID] == "" || row.Kind == "" || !validSessionChild(row.ID, row.WorkspaceTabID, row.Position, panes, positions) {
			return false
		}
	}
	layouts := make(map[string]bool, len(s.LayoutSnapshots))
	for _, row := range s.LayoutSnapshots {
		if tabs[row.WorkspaceTabID] == "" || layouts[row.WorkspaceTabID] || row.LayoutVersion < 1 {
			return false
		}
		layouts[row.WorkspaceTabID] = true
	}
	return true
}

func (h *hostServices) replaceSessionSnapshot(ctx context.Context, tx *sql.Tx, generation string, previous, next sessionSnapshot, output io.Writer) error {
	if err := deleteSessionSnapshot(ctx, tx); err != nil {
		return err
	}
	if err := insertSessionSnapshot(ctx, tx, next); err != nil {
		return err
	}
	return h.stageSessionMutation(ctx, tx, generation, previous, next, output)
}

func (h *hostServices) stageSessionMutation(ctx context.Context, tx *sql.Tx, generation string, previous, next sessionSnapshot, output io.Writer) error {
	tabs := make(map[string]bool, len(next.WorkspaceTabs))
	for _, row := range next.WorkspaceTabs {
		tabs[row.ID] = true
	}
	removed := []sessionRemovedTab{}
	for _, row := range previous.WorkspaceTabs {
		if !tabs[row.ID] {
			removed = append(removed, sessionRemovedTab{row.WorkspaceID, row.ID})
		}
	}
	stored, err := readSessionSnapshot(ctx, tx)
	if err != nil {
		return err
	}
	token, err := h.sessionRevision(generation, stored, h.sessionCounter+1)
	if err != nil {
		return err
	}
	// If staging the acknowledgement fails, the caller rolls back the mutation.
	return json.NewEncoder(output).Encode(sessionReplaceResult{token, removed})
}

func deleteSessionSnapshot(ctx context.Context, tx *sql.Tx) error {
	for _, table := range []string{"session_layout_snapshots", "session_pane_tabs", "session_workspace_tabs", "session_workspaces", "session_windows"} {
		if _, err := tx.ExecContext(ctx, "DELETE FROM "+table); err != nil {
			return err
		}
	}
	return nil
}

func insertSessionSnapshot(ctx context.Context, tx *sql.Tx, snapshot sessionSnapshot) error {
	for _, r := range snapshot.Windows {
		if _, err := tx.ExecContext(ctx, "INSERT INTO session_windows (id, selected_workspace_id, payload, updated_at) VALUES (?, ?, ?, ?)",
			r.ID, r.SelectedWorkspaceID, r.Payload, r.UpdatedAt); err != nil {
			return err
		}
	}
	for _, r := range snapshot.Workspaces {
		if _, err := tx.ExecContext(ctx, "INSERT INTO session_workspaces (id, window_id, position, payload, updated_at) VALUES (?, ?, ?, ?, ?)",
			r.ID, r.WindowID, *r.Position, r.Payload, r.UpdatedAt); err != nil {
			return err
		}
	}
	for _, r := range snapshot.WorkspaceTabs {
		if _, err := tx.ExecContext(ctx, "INSERT INTO session_workspace_tabs (id, window_id, workspace_id, position, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
			r.ID, r.WindowID, r.WorkspaceID, *r.Position, r.Payload, r.UpdatedAt); err != nil {
			return err
		}
	}
	for _, r := range snapshot.PaneTabs {
		if _, err := tx.ExecContext(ctx, "INSERT INTO session_pane_tabs (id, workspace_tab_id, position, kind, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
			r.ID, r.WorkspaceTabID, *r.Position, r.Kind, r.Payload, r.UpdatedAt); err != nil {
			return err
		}
	}
	for _, r := range snapshot.LayoutSnapshots {
		if _, err := tx.ExecContext(ctx, "INSERT INTO session_layout_snapshots (workspace_tab_id, layout_version, payload, updated_at) VALUES (?, ?, ?, ?)",
			r.WorkspaceTabID, r.LayoutVersion, r.Payload, r.UpdatedAt); err != nil {
			return err
		}
	}
	return nil
}
