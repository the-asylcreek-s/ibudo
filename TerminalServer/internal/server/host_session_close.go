package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"time"
)

// pane.close and tab.close: the app asks, the server decides. Beyond the layout
// edit, commitSession ends the removed panes' terminals and retires their SSH
// bindings. Apps resend with acknowledged after the user confirms.

type paneCloseArguments struct {
	PaneID       string `json:"paneID"`
	Acknowledged bool   `json:"acknowledged"`
}

type tabCloseArguments struct {
	WorkspaceTabID string `json:"workspaceTabID"`
	Acknowledged   bool   `json:"acknowledged"`
}

// paneClose removes the pane. A tab's last pane closes the tab, but only under
// the close_workspace_tab policy and when the workspace has another tab.
func paneClose(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[paneCloseArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	pane, err := readSessionPane(ctx, tx, args.PaneID)
	if err != nil {
		return nil, err
	}
	panes, err := readTabPanes(ctx, tx, pane.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	layout, version, err := readTabLayout(ctx, tx, pane.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	var tabs []sessionWorkspaceTab
	if len(panes) == 1 {
		policy, _ := loadTerminalPolicy(h.terminalPolicyPath)
		if policy.WhenLastPaneExits == closeWorkspaceTabPolicy {
			if tabs, err = workspaceTabs(ctx, tx, pane.WorkspaceTabID); err != nil {
				return nil, err
			}
		}
		if len(tabs) < 2 {
			return nil, sessionRefusal("last_pane_rejected")
		}
	}
	if !args.Acknowledged && needsConfirmation(h, []sessionPaneTab{pane}) {
		return nil, sessionRefusal("requires_confirmation")
	}
	if len(panes) > 1 {
		return removePaneEffect(ctx, tx, pane, panes, layout, version, now)
	}
	return deleteTabEffect(ctx, tx, pane.WorkspaceTabID, tabs, panes, now)
}

// tabClose deletes the tab and its panes. A workspace's only tab stays.
func tabClose(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[tabCloseArguments](bytes.NewReader(arguments))
	if args == nil || args.WorkspaceTabID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	tabs, err := workspaceTabs(ctx, tx, args.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	if len(tabs) == 1 {
		return nil, sessionRefusal("last_workspace_tab")
	}
	panes, err := readTabPanes(ctx, tx, args.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	if !args.Acknowledged && needsConfirmation(h, panes) {
		return nil, sessionRefusal("requires_confirmation")
	}
	return deleteTabEffect(ctx, tx, args.WorkspaceTabID, tabs, panes, now)
}

// needsConfirmation reports whether closing the panes would end work the user
// may want: a terminal with a foreground job, or a live managed SSH connection.
// The caller holds h.owner.mu.
func needsConfirmation(h *hostServices, panes []sessionPaneTab) bool {
	if h.owner == nil {
		return false
	}
	for _, pane := range panes {
		switch pane.Kind {
		case "terminal":
			if t := h.owner.terminals[pane.ID]; t != nil {
				t.mu.Lock()
				busy := !t.exited && t.busy()
				t.mu.Unlock()
				if busy {
					return true
				}
			}
		case "sshTerminal":
			if c := h.owner.sshConnectionForPaneLocked(pane.ID); c != nil && !c.snapshot.isDown() {
				return true
			}
		}
	}
	return false
}
