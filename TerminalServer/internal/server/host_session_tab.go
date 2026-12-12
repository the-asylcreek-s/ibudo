package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"slices"
	"strings"
	"time"

	"ibudo-terminal-server/internal/activity"
)

// Rename and reorder commands for workspace tabs and workspaces. Each writes
// only the rows whose payload or position changes.

type tabRenameArguments struct {
	WorkspaceTabID string `json:"workspaceTabID"`
	Title          string `json:"title"`
}

type tabClearTitleArguments struct {
	WorkspaceTabID string `json:"workspaceTabID"`
}

type tabReorderArguments struct {
	WorkspaceTabID       string `json:"workspaceTabID"`
	BeforeWorkspaceTabID string `json:"beforeWorkspaceTabID"`
}

type workspaceRenameArguments struct {
	WorkspaceID string `json:"workspaceID"`
	Name        string `json:"name"`
}

func tabRename(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[tabRenameArguments](bytes.NewReader(arguments))
	if args == nil || args.WorkspaceTabID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	tab, err := readSessionTab(ctx, tx, args.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	title := strings.TrimSpace(args.Title)
	if title == "" {
		return nil, sessionRefusal("invalid_tab_title")
	}
	return writeTabTitle(ctx, tx, tab, &title, now)
}

func tabClearTitle(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[tabClearTitleArguments](bytes.NewReader(arguments))
	if args == nil || args.WorkspaceTabID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	tab, err := readSessionTab(ctx, tx, args.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	return writeTabTitle(ctx, tx, tab, nil, now)
}

// writeTabTitle sets the tab's title override, or removes it for a nil title.
// It writes only that tab row, and nothing when the payload would not change.
func writeTabTitle(ctx context.Context, tx *sql.Tx, tab sessionWorkspaceTab, title *string, now time.Time) (*sessionEffect, error) {
	payload, err := setTitleOverride(tab.Payload, title)
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	if payload == tab.Payload {
		return nil, nil
	}
	tab.Payload, tab.UpdatedAt = payload, activity.Timestamp(now)
	if _, err := tx.ExecContext(ctx, "UPDATE session_workspace_tabs SET payload = ?, updated_at = ? WHERE id = ?",
		tab.Payload, tab.UpdatedAt, tab.ID); err != nil {
		return nil, err
	}
	return &sessionEffect{upserts: sessionSnapshot{WorkspaceTabs: []sessionWorkspaceTab{tab}}}, nil
}

// tabReorder moves the tab before another tab of its workspace, or to the end,
// then renumbers the workspace's tab positions 0..n-1. It writes only the rows
// whose position changes.
func tabReorder(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[tabReorderArguments](bytes.NewReader(arguments))
	if args == nil || args.WorkspaceTabID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	moved, err := readSessionTab(ctx, tx, args.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	tabs, err := readWorkspaceTabs(ctx, tx, moved.WorkspaceID)
	if err != nil {
		return nil, err
	}
	before := args.BeforeWorkspaceTabID
	if before != "" && !slices.ContainsFunc(tabs, func(t sessionWorkspaceTab) bool { return t.ID == before }) {
		return nil, sessionRefusal("tab_not_found")
	}
	if before == moved.ID {
		return nil, nil
	}
	reordered := slices.DeleteFunc(slices.Clone(tabs), func(t sessionWorkspaceTab) bool { return t.ID == moved.ID })
	at := len(reordered)
	if before != "" {
		at = slices.IndexFunc(reordered, func(t sessionWorkspaceTab) bool { return t.ID == before })
	}
	reordered = slices.Insert(reordered, at, moved)
	if slices.EqualFunc(tabs, reordered, func(a, b sessionWorkspaceTab) bool { return a.ID == b.ID }) {
		return nil, nil
	}

	effect := &sessionEffect{}
	if err := renumberTabs(ctx, tx, reordered, "", now, &effect.upserts); err != nil {
		return nil, err
	}
	return effect, nil
}

// renumberTabs sets ordered's positions to 0..n-1 and writes only the rows whose
// position changes, except skipID, a row the caller writes itself.
func renumberTabs(ctx context.Context, tx *sql.Tx, ordered []sessionWorkspaceTab, skipID string, now time.Time, upserts *sessionSnapshot) error {
	stamp := activity.Timestamp(now)
	for position, tab := range ordered {
		if tab.ID == skipID || (tab.Position != nil && *tab.Position == position) {
			continue
		}
		index := position
		tab.Position, tab.UpdatedAt = &index, stamp
		if _, err := tx.ExecContext(ctx, "UPDATE session_workspace_tabs SET position = ?, updated_at = ? WHERE id = ?", index, stamp, tab.ID); err != nil {
			return err
		}
		upserts.WorkspaceTabs = append(upserts.WorkspaceTabs, tab)
	}
	return nil
}

func workspaceRename(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[workspaceRenameArguments](bytes.NewReader(arguments))
	if args == nil || args.WorkspaceID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	workspace, err := readSessionWorkspace(ctx, tx, args.WorkspaceID)
	if err != nil {
		return nil, err
	}
	name := strings.TrimSpace(args.Name)
	if name == "" {
		return nil, sessionRefusal("invalid_workspace_name")
	}
	if err := refuseDefaultWorkspace(workspace); err != nil {
		return nil, err
	}
	payload, err := setPayloadField(workspace.Payload, "name", &name)
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	if payload == workspace.Payload {
		return nil, nil
	}
	workspace.Payload, workspace.UpdatedAt = payload, activity.Timestamp(now)
	if _, err := tx.ExecContext(ctx, "UPDATE session_workspaces SET payload = ?, updated_at = ? WHERE id = ?",
		workspace.Payload, workspace.UpdatedAt, workspace.ID); err != nil {
		return nil, err
	}
	return &sessionEffect{upserts: sessionSnapshot{Workspaces: []sessionWorkspace{workspace}}}, nil
}

// refuseDefaultWorkspace refuses the base workspace, which is never renamed or deleted.
func refuseDefaultWorkspace(workspace sessionWorkspace) error {
	var current struct {
		IsDefault bool `json:"isDefault"`
	}
	if json.Unmarshal([]byte(workspace.Payload), &current) != nil {
		return sessionRefusal("internal_error")
	}
	if current.IsDefault {
		return sessionRefusal("protected_default_workspace")
	}
	return nil
}

func readSessionTab(ctx context.Context, tx *sql.Tx, id string) (sessionWorkspaceTab, error) {
	var tab sessionWorkspaceTab
	err := tx.QueryRowContext(ctx,
		"SELECT id, window_id, workspace_id, position, payload, updated_at FROM session_workspace_tabs WHERE id = ?", id).
		Scan(&tab.ID, &tab.WindowID, &tab.WorkspaceID, &tab.Position, &tab.Payload, &tab.UpdatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return tab, sessionRefusal("tab_not_found")
	}
	return tab, err
}

func readSessionWorkspace(ctx context.Context, tx *sql.Tx, id string) (sessionWorkspace, error) {
	var workspace sessionWorkspace
	err := tx.QueryRowContext(ctx,
		"SELECT id, window_id, position, payload, updated_at FROM session_workspaces WHERE id = ?", id).
		Scan(&workspace.ID, &workspace.WindowID, &workspace.Position, &workspace.Payload, &workspace.UpdatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return workspace, sessionRefusal("workspace_not_found")
	}
	return workspace, err
}

func readWorkspaceTabs(ctx context.Context, tx *sql.Tx, workspaceID string) ([]sessionWorkspaceTab, error) {
	rows, err := tx.QueryContext(ctx,
		"SELECT id, window_id, workspace_id, position, payload, updated_at FROM session_workspace_tabs WHERE workspace_id = ? ORDER BY position, id", workspaceID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var tabs []sessionWorkspaceTab
	for rows.Next() {
		var tab sessionWorkspaceTab
		if err := rows.Scan(&tab.ID, &tab.WindowID, &tab.WorkspaceID, &tab.Position, &tab.Payload, &tab.UpdatedAt); err != nil {
			return nil, err
		}
		tabs = append(tabs, tab)
	}
	return tabs, rows.Err()
}
