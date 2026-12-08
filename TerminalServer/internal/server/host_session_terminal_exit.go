package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	"os"
	"slices"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/layout"
)

// When a pane's shell exits on its own, the server applies the exit policy once,
// in one session write. Apps only mark the process as exited and draw the rows
// that arrive.

const closeWorkspaceTabPolicy = "close_workspace_tab"

// policyExitLocked names the pane whose exit the policy applies to, or "": not
// an exit the app asked for, and for a managed SSH terminal only a clean one.
// Requires s.mu.
func (s *server) policyExitLocked(t *terminal, code int, intentional bool) string {
	if s.host == nil || intentional {
		return ""
	}
	if t.managed == nil {
		return t.id
	}
	c := s.sshConnections[t.managed.ConnectionID]
	if code != 0 || c == nil || c.snapshot.Resource.Generation != t.managed.Generation {
		return ""
	}
	return c.snapshot.PaneID
}

// applyTerminalExit holds no lock on entry. A failure is logged and nothing
// else happens: the pane keeps its exited terminal and the user can close it.
func (h *hostServices) applyTerminalExit(ctx context.Context, paneID string) {
	// This runs on the shell's reader goroutine, outside any handler's guard.
	defer func() {
		if p := recover(); p != nil {
			logHandlerPanic("terminal exit policy", p)
		}
	}()
	policy, _ := loadTerminalPolicy(h.terminalPolicyPath)
	_, code := h.writeSession(ctx, true, func(tx *sql.Tx, now time.Time) (*sessionEffect, error) {
		return exitedPaneEffect(ctx, h, tx, paneID, policy.WhenLastPaneExits, now)
	})
	if code != "" {
		log.Printf("terminal exit policy for pane %s failed: %s", paneID, code)
	}
}

// exitedPaneEffect applies the rules in order: a tab with other panes loses the
// pane, else close_workspace_tab closes the tab unless it is the workspace's
// last, else the pane becomes a fresh terminal. A missing pane is a no-op.
func exitedPaneEffect(ctx context.Context, h *hostServices, tx *sql.Tx, paneID, policy string, now time.Time) (*sessionEffect, error) {
	pane, err := readSessionPane(ctx, tx, paneID)
	if errors.Is(err, sessionRefusal("pane_not_found")) || (err == nil && pane.Kind != "terminal" && pane.Kind != "sshTerminal") {
		return nil, nil
	}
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
	if len(panes) > 1 {
		return removePaneEffect(ctx, tx, pane, panes, layout, version, now)
	}
	if policy == closeWorkspaceTabPolicy {
		tabs, err := workspaceTabs(ctx, tx, pane.WorkspaceTabID)
		if err != nil {
			return nil, err
		}
		if len(tabs) > 1 {
			return deleteTabEffect(ctx, tx, pane.WorkspaceTabID, tabs, panes, now)
		}
	}
	return replaceExitedPane(ctx, h, tx, pane, layout, version, now)
}

// removePaneEffect deletes one pane of a tab with several, closes its slot in
// the layout and closes the gap in the siblings' positions.
func removePaneEffect(ctx context.Context, tx *sql.Tx, pane sessionPaneTab, panes []sessionPaneTab,
	layout *layout.Payload, version int, now time.Time) (*sessionEffect, error) {
	remaining := slices.DeleteFunc(slices.Clone(panes), func(p sessionPaneTab) bool { return p.ID == pane.ID })
	ids := make([]string, len(remaining))
	for i, p := range remaining {
		ids[i] = p.ID
	}
	if layout.LayoutState.RemovePane(pane.ID, now) != nil || layout.LayoutState.Validate(ids) != nil {
		return nil, sessionRefusal("invalid_layout")
	}
	if _, err := tx.ExecContext(ctx, "DELETE FROM session_pane_tabs WHERE id = ?", pane.ID); err != nil {
		return nil, err
	}
	effect := &sessionEffect{removedPanes: []sessionPaneTab{pane}, deletes: []sessionRowKey{{sessionTablePaneTabs, pane.ID}}}
	stamp := activity.Timestamp(now)
	for position, sibling := range remaining {
		if sibling.Position != nil && *sibling.Position == position {
			continue
		}
		sibling.Position, sibling.UpdatedAt = &position, stamp
		if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET position = ?, updated_at = ? WHERE id = ?", position, stamp, sibling.ID); err != nil {
			return nil, err
		}
		effect.upserts.PaneTabs = append(effect.upserts.PaneTabs, sibling)
	}
	if err := writeLayoutEffect(ctx, tx, effect, pane.WorkspaceTabID, version, layout, now); err != nil {
		return nil, err
	}
	return effect, nil
}

// workspaceTabs reads the tabs of the workspace that holds tabID, in position
// order, or refuses with tab_not_found.
func workspaceTabs(ctx context.Context, tx *sql.Tx, tabID string) ([]sessionWorkspaceTab, error) {
	rows, err := tx.QueryContext(ctx, `SELECT id, window_id, workspace_id, position, payload, updated_at FROM session_workspace_tabs
		WHERE workspace_id = (SELECT workspace_id FROM session_workspace_tabs WHERE id = ?) ORDER BY position, id`, tabID)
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
	if err := rows.Err(); err != nil {
		return nil, err
	}
	rows.Close()
	if len(tabs) == 0 {
		return nil, sessionRefusal("tab_not_found")
	}
	return tabs, nil
}

// deleteTabEffect deletes the tab, its pane rows (panes) and its layout row, and
// closes the gap in the workspace's tab positions (tabs). The caller has checked
// the tab is not the workspace's only one.
func deleteTabEffect(ctx context.Context, tx *sql.Tx, tabID string, tabs []sessionWorkspaceTab,
	panes []sessionPaneTab, now time.Time) (*sessionEffect, error) {
	for _, statement := range []string{
		"DELETE FROM session_pane_tabs WHERE workspace_tab_id = ?",
		"DELETE FROM session_layout_snapshots WHERE workspace_tab_id = ?",
		"DELETE FROM session_workspace_tabs WHERE id = ?",
	} {
		if _, err := tx.ExecContext(ctx, statement, tabID); err != nil {
			return nil, err
		}
	}
	effect := &sessionEffect{removedPanes: panes}
	for _, pane := range panes {
		effect.deletes = append(effect.deletes, sessionRowKey{sessionTablePaneTabs, pane.ID})
	}
	effect.deletes = append(effect.deletes, sessionRowKey{sessionTableLayouts, tabID}, sessionRowKey{sessionTableWorkspaceTabs, tabID})
	stamp := activity.Timestamp(now)
	position := 0
	for _, tab := range tabs {
		if tab.ID == tabID {
			continue
		}
		if tab.Position == nil || *tab.Position != position {
			at := position
			tab.Position, tab.UpdatedAt = &at, stamp
			if _, err := tx.ExecContext(ctx, "UPDATE session_workspace_tabs SET position = ?, updated_at = ? WHERE id = ?", at, stamp, tab.ID); err != nil {
				return nil, err
			}
			effect.upserts.WorkspaceTabs = append(effect.upserts.WorkspaceTabs, tab)
		}
		position++
	}
	return effect, nil
}

// replaceExitedPane puts a fresh local terminal in the exited pane's slot and position.
func replaceExitedPane(ctx context.Context, h *hostServices, tx *sql.Tx, pane sessionPaneTab,
	layout *layout.Payload, version int, now time.Time) (*sessionEffect, error) {
	paneID, err := newSessionID()
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	if layout.LayoutState.ReplacePane(pane.ID, paneID, now) != nil || layout.LayoutState.Validate([]string{paneID}) != nil {
		return nil, sessionRefusal("invalid_layout")
	}
	var old struct {
		GeneratedTitle string  `json:"generatedTitle"`
		TitleOverride  *string `json:"titleOverride"`
	}
	_ = json.Unmarshal([]byte(pane.Payload), &old)
	if old.GeneratedTitle == "" {
		old.GeneratedTitle = "Terminal 1"
	}
	args := &paneCreateArguments{WorkspaceTabID: pane.WorkspaceTabID, Kind: "terminal"}
	payload, err := encodePanePayload(args, paneID, old.GeneratedTitle, "terminalContext", terminalPaneContext(replacementCWD(h, pane)))
	if err == nil && old.TitleOverride != nil {
		payload, err = setTitleOverride(payload, old.TitleOverride)
	}
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	stamp := activity.Timestamp(now)
	if _, err := tx.ExecContext(ctx, "DELETE FROM session_pane_tabs WHERE id = ?", pane.ID); err != nil {
		return nil, err
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO session_pane_tabs (id, workspace_tab_id, position, kind, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
		paneID, pane.WorkspaceTabID, pane.Position, "terminal", payload, stamp); err != nil {
		return nil, err
	}
	effect := &sessionEffect{removedPanes: []sessionPaneTab{pane}, deletes: []sessionRowKey{{sessionTablePaneTabs, pane.ID}}}
	effect.upserts.PaneTabs = []sessionPaneTab{{ID: paneID, WorkspaceTabID: pane.WorkspaceTabID, Position: pane.Position, Kind: "terminal",
		sessionRow: sessionRow{Payload: payload, UpdatedAt: stamp}}}
	if err := writeLayoutEffect(ctx, tx, effect, pane.WorkspaceTabID, version, layout, now); err != nil {
		return nil, err
	}
	return effect, nil
}

// replacementCWD is the directory the shell last reported, else the one the
// pane asked for, else home. A replaced SSH pane starts in home. The caller
// holds h.owner.mu.
func replacementCWD(h *hostServices, pane sessionPaneTab) string {
	if pane.Kind == "terminal" {
		if cwd := paneCWD(h, pane); cwd != "" {
			return cwd
		}
	}
	home, _ := os.UserHomeDir()
	return home
}

func writeLayoutEffect(ctx context.Context, tx *sql.Tx, effect *sessionEffect, tabID string, version int, layout *layout.Payload, now time.Time) error {
	encoded, err := layout.Encode()
	if err != nil {
		return sessionRefusal("internal_error")
	}
	row, err := writeTabLayout(ctx, tx, tabID, version, encoded, now)
	effect.upserts.LayoutSnapshots = []sessionLayout{row}
	return err
}
