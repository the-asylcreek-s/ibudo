package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"time"
)

// workspace.delete removes the workspace with every tab, pane and layout row.
// commitSession ends the removed panes' terminals and retires their SSH
// bindings. Apps resend with acknowledged after the user confirms. Remaining
// workspace positions are not renumbered: gaps are valid.

type workspaceDeleteArguments struct {
	WorkspaceID  string `json:"workspaceID"`
	Acknowledged bool   `json:"acknowledged"`
}

func workspaceDelete(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, _ time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[workspaceDeleteArguments](bytes.NewReader(arguments))
	if args == nil || args.WorkspaceID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	workspace, err := readSessionWorkspace(ctx, tx, args.WorkspaceID)
	if err != nil {
		return nil, err
	}
	if err := refuseDefaultWorkspace(workspace); err != nil {
		return nil, err
	}
	tabs, err := readWorkspaceTabs(ctx, tx, workspace.ID)
	if err != nil {
		return nil, err
	}
	var panes []sessionPaneTab
	for _, tab := range tabs {
		tabPanes, err := readTabPanes(ctx, tx, tab.ID)
		if err != nil {
			return nil, err
		}
		panes = append(panes, tabPanes...)
	}
	if !args.Acknowledged && needsConfirmation(h, panes) {
		return nil, sessionRefusal("requires_confirmation")
	}
	// The tab rows go last: the other statements find their rows through them.
	for _, statement := range []string{
		"DELETE FROM session_pane_tabs WHERE workspace_tab_id IN (SELECT id FROM session_workspace_tabs WHERE workspace_id = ?1)",
		"DELETE FROM session_layout_snapshots WHERE workspace_tab_id IN (SELECT id FROM session_workspace_tabs WHERE workspace_id = ?1)",
		"DELETE FROM session_workspace_tabs WHERE workspace_id = ?1",
		"DELETE FROM session_workspaces WHERE id = ?1",
	} {
		if _, err := tx.ExecContext(ctx, statement, workspace.ID); err != nil {
			return nil, err
		}
	}
	effect := &sessionEffect{removedPanes: panes}
	for _, pane := range panes {
		effect.deletes = append(effect.deletes, sessionRowKey{sessionTablePaneTabs, pane.ID})
	}
	for _, tab := range tabs {
		effect.deletes = append(effect.deletes, sessionRowKey{sessionTableLayouts, tab.ID}, sessionRowKey{sessionTableWorkspaceTabs, tab.ID})
	}
	effect.deletes = append(effect.deletes, sessionRowKey{sessionTableWorkspaces, workspace.ID})
	return effect, nil
}
