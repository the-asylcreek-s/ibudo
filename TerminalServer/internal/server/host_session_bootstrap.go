package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/layout"
)

func sessionBootstrap(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	if decodeSessionRequest[struct{}](bytes.NewReader(arguments)) == nil {
		return nil, sessionRefusal("invalid_request")
	}
	var hasRows bool
	if err := tx.QueryRowContext(ctx, `SELECT
		EXISTS (SELECT 1 FROM session_windows) OR
		EXISTS (SELECT 1 FROM session_workspaces) OR
		EXISTS (SELECT 1 FROM session_workspace_tabs) OR
		EXISTS (SELECT 1 FROM session_pane_tabs) OR
		EXISTS (SELECT 1 FROM session_layout_snapshots)`).Scan(&hasRows); err != nil || hasRows {
		return nil, err
	}
	keys, err := readSessionResetKeys(ctx, tx)
	if err != nil {
		return nil, err
	}
	if len(keys) != 0 {
		return nil, sessionRefusal("owner_reset_pending")
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return nil, sessionRefusal("cwd_unavailable")
	}
	ids, err := newSessionIDs(3)
	if err != nil {
		return nil, err
	}
	const windowID, workspaceID = "main-window", "base"
	payload, err := encodeJSON(map[string]any{
		"version": 2, "selectedWorkspaceID": workspaceID, "isMiniaturized": false,
		"isFullscreen": false, "updatedAt": layout.Timestamp(now),
	})
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	window := sessionWindow{ID: windowID, SelectedWorkspaceID: workspaceID,
		sessionRow: sessionRow{Payload: string(payload), UpdatedAt: activity.Timestamp(now)}}
	if _, err := tx.ExecContext(ctx, "INSERT INTO session_windows (id, selected_workspace_id, payload, updated_at) VALUES (?, ?, ?, ?)",
		window.ID, window.SelectedWorkspaceID, window.Payload, window.UpdatedAt); err != nil {
		return nil, err
	}
	effect := &sessionEffect{upserts: sessionSnapshot{Windows: []sessionWindow{window}}}
	if err := insertSessionWorkspace(ctx, tx, windowID, workspaceID, ids[0], workspaceID, 1, true, now, &effect.upserts); err != nil {
		return nil, err
	}
	tab := newTab{windowID: windowID, workspaceID: workspaceID, tabID: ids[0], paneID: ids[1], slotID: ids[2], cwd: home, selectSlot: true}
	if err := tab.write(ctx, tx, "Tab 1", now, &effect.upserts); err != nil {
		return nil, err
	}
	effect.created = map[string]string{"windowID": windowID, "workspaceID": workspaceID, "tabID": tab.tabID, "paneID": tab.paneID, "slotID": tab.slotID}
	return effect, nil
}
