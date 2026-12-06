package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	"os"
	"slices"
	"time"
)

// When a pane's shell exits on its own, the server applies the exit policy once,
// in one session write. Apps only mark the process as exited and draw the rows
// that arrive.

const closeWorkspaceTabPolicy = "close_workspace_tab"

// terminalExit is an exit the policy applies to.
type terminalExit struct {
	paneID string
	cwd    string // the directory the shell reported at exit, "" if none
	policy string // the policy at exit, "" to read it now
}

// policyExitLocked says which pane's exit the policy applies to, or nil: not an
// exit the app asked for, and for a managed SSH terminal only a clean one.
// Requires s.mu.
func (s *server) policyExitLocked(t *terminal, code int, intentional bool, exitContext *terminalExitContext) *terminalExit {
	if s.host == nil || intentional {
		return nil
	}
	if t.managed == nil {
		exit := &terminalExit{paneID: t.id}
		if exitContext != nil {
			exit.cwd, exit.policy = exitContext.CWD, exitContext.Policy
		}
		return exit
	}
	c := s.sshConnections[t.managed.ConnectionID]
	if code != 0 || c == nil || c.snapshot.Resource.Generation != t.managed.Generation {
		return nil
	}
	return &terminalExit{paneID: c.snapshot.PaneID}
}

// applyTerminalExit holds no lock on entry. A failure is logged and nothing
// else happens: the pane keeps its exited terminal and the user can close it.
func (h *hostServices) applyTerminalExit(ctx context.Context, exit terminalExit) {
	// This runs on the shell's reader goroutine, outside any handler's guard.
	defer func() {
		if p := recover(); p != nil {
			logHandlerPanic("terminal exit policy", p)
		}
	}()
	if exit.policy == "" {
		policy, _ := loadTerminalPolicy(h.terminalPolicyPath)
		exit.policy = policy.WhenLastPaneExits
	}
	_, code := h.writeSession(ctx, true, func(tx *sql.Tx, now time.Time) (*sessionEffect, error) {
		return exitedPaneEffect(ctx, h, tx, exit, now)
	})
	if code != "" {
		log.Printf("terminal exit policy for pane %s failed: %s", exit.paneID, code)
	}
}

// exitedPaneEffect applies the rules in order: a tab with other panes loses the
// pane, else close_workspace_tab closes the tab unless it is the workspace's
// last, else the pane becomes a fresh terminal. A missing pane is a no-op.
func exitedPaneEffect(ctx context.Context, h *hostServices, tx *sql.Tx, exit terminalExit, now time.Time) (*sessionEffect, error) {
	pane, err := readSessionPane(ctx, tx, exit.paneID)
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
		return removeExitedPane(ctx, tx, pane, panes, layout, version, now)
	}
	if exit.policy == closeWorkspaceTabPolicy {
		if effect, err := closeExitedTab(ctx, tx, pane, now); effect != nil || err != nil {
			return effect, err
		}
	}
	return replaceExitedPane(ctx, h, tx, pane, exit, layout, version, now)
}

func removeExitedPane(ctx context.Context, tx *sql.Tx, pane sessionPaneTab, panes []sessionPaneTab,
	layout *layoutPayload, version int, now time.Time) (*sessionEffect, error) {
	remaining := slices.DeleteFunc(slices.Clone(panes), func(p sessionPaneTab) bool { return p.ID == pane.ID })
	ids := make([]string, len(remaining))
	for i, p := range remaining {
		ids[i] = p.ID
	}
	if layout.LayoutState.removePane(pane.ID, now) != nil || layout.LayoutState.validate(ids) != nil {
		return nil, sessionRefusal("invalid_layout")
	}
	if _, err := tx.ExecContext(ctx, "DELETE FROM session_pane_tabs WHERE id = ?", pane.ID); err != nil {
		return nil, err
	}
	effect := &sessionEffect{removedPanes: []sessionPaneTab{pane}, deletes: []sessionRowKey{{sessionTablePaneTabs, pane.ID}}}
	stamp := activityTimestamp(now)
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

// closeExitedTab deletes the tab, its pane rows and its layout row, and closes
// the gap in the workspace's tab positions. It returns nil, nil when the tab is
// the workspace's only one.
func closeExitedTab(ctx context.Context, tx *sql.Tx, pane sessionPaneTab, now time.Time) (*sessionEffect, error) {
	rows, err := tx.QueryContext(ctx, `SELECT id, window_id, workspace_id, position, payload, updated_at FROM session_workspace_tabs
		WHERE workspace_id = (SELECT workspace_id FROM session_workspace_tabs WHERE id = ?) ORDER BY position, id`, pane.WorkspaceTabID)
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
	if len(tabs) == 1 {
		return nil, nil
	}
	for _, statement := range []string{
		"DELETE FROM session_pane_tabs WHERE workspace_tab_id = ?",
		"DELETE FROM session_layout_snapshots WHERE workspace_tab_id = ?",
		"DELETE FROM session_workspace_tabs WHERE id = ?",
	} {
		if _, err := tx.ExecContext(ctx, statement, pane.WorkspaceTabID); err != nil {
			return nil, err
		}
	}
	effect := &sessionEffect{removedPanes: []sessionPaneTab{pane}, deletes: []sessionRowKey{
		{sessionTablePaneTabs, pane.ID}, {sessionTableLayouts, pane.WorkspaceTabID}, {sessionTableWorkspaceTabs, pane.WorkspaceTabID},
	}}
	stamp := activityTimestamp(now)
	position := 0
	for _, tab := range tabs {
		if tab.ID == pane.WorkspaceTabID {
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
func replaceExitedPane(ctx context.Context, h *hostServices, tx *sql.Tx, pane sessionPaneTab, exit terminalExit,
	layout *layoutPayload, version int, now time.Time) (*sessionEffect, error) {
	paneID, err := newSessionID()
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	if layout.LayoutState.replacePane(pane.ID, paneID, now) != nil || layout.LayoutState.validate([]string{paneID}) != nil {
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
	payload, err := encodePanePayload(args, paneID, old.GeneratedTitle, "terminalContext", terminalPaneContext(replacementCWD(h, pane, exit)))
	if err == nil && old.TitleOverride != nil {
		payload, err = setTitleOverride(payload, old.TitleOverride)
	}
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	stamp := activityTimestamp(now)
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

// replacementCWD is the directory the shell reported at exit, else the one the
// pane asked for, else home. A replaced SSH pane starts in home.
func replacementCWD(h *hostServices, pane sessionPaneTab, exit terminalExit) string {
	if pane.Kind == "terminal" {
		if exit.cwd != "" {
			return exit.cwd
		}
		if cwd := paneCWD(h, pane); cwd != "" {
			return cwd
		}
	}
	home, _ := os.UserHomeDir()
	return home
}

func writeLayoutEffect(ctx context.Context, tx *sql.Tx, effect *sessionEffect, tabID string, version int, layout *layoutPayload, now time.Time) error {
	encoded, err := layout.encode()
	if err != nil {
		return sessionRefusal("internal_error")
	}
	row, err := writeTabLayout(ctx, tx, tabID, version, encoded, now)
	effect.upserts.LayoutSnapshots = []sessionLayout{row}
	return err
}
