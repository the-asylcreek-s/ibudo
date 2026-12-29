package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"slices"
	"time"
)

// pane.move_to_tab moves a pane into another tab of its workspace. Only rows
// change. The terminal, SSH connection and pending program are keyed by the pane
// id and carry on, so the pane must never be one of the effect's removedPanes.

type paneMoveToTabArguments struct {
	PaneID       string `json:"paneID"`
	TargetPaneID string `json:"targetPaneID"`
	Placement    string `json:"placement"`
}

func paneMoveToTab(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[paneMoveToTabArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" || args.TargetPaneID == "" || !validPlacement(args.Placement) {
		return nil, sessionRefusal("invalid_request")
	}
	pane, err := readSessionPane(ctx, tx, args.PaneID)
	if err != nil {
		return nil, err
	}
	target, err := readSessionPane(ctx, tx, args.TargetPaneID)
	if err != nil {
		return nil, err
	}
	// A diff pane's context names its tab, for its comments and for reuse by diff.open.
	if pane.Kind == "diff" || pane.WorkspaceTabID == target.WorkspaceTabID {
		return nil, sessionRefusal("invalid_request")
	}
	sourceTab, err := readSessionTab(ctx, tx, pane.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	targetTab, err := readSessionTab(ctx, tx, target.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	if sourceTab.WorkspaceID != targetTab.WorkspaceID {
		return nil, sessionRefusal("invalid_request")
	}

	panes, err := readTabPanes(ctx, tx, targetTab.ID)
	if err != nil {
		return nil, err
	}
	layout, version, err := readTabLayout(ctx, tx, targetTab.ID)
	if err != nil {
		return nil, err
	}
	state := &layout.LayoutState
	slot := state.SlotHolding(target.ID)
	if slot == nil {
		return nil, sessionRefusal("invalid_layout")
	}
	if _, err := h.placePane(state, args.Placement, slot.ID, target.ID, pane.ID, now); err != nil {
		return nil, err
	}

	pane.Payload, err = setPayloadField(pane.Payload, "workspaceTabID", &targetTab.ID)
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	pane.WorkspaceTabID = targetTab.ID
	// With no position, writePanePositions always writes the row and adds it to the batch.
	pane.Position = nil
	panes = append(panes, pane)
	if state.Validate(paneIDs(panes)) != nil {
		return nil, sessionRefusal("invalid_layout")
	}
	// The row moves before leaveTab, which deletes the pane rows of an emptied tab.
	if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET workspace_tab_id = ?, payload = ? WHERE id = ?",
		pane.WorkspaceTabID, pane.Payload, pane.ID); err != nil {
		return nil, err
	}
	effect, err := leaveTab(ctx, tx, sourceTab.ID, pane.ID, now)
	if err != nil {
		return nil, err
	}
	if err := writePanePositions(ctx, tx, effect, panes, layoutPaneOrder(state, panes), now); err != nil {
		return nil, err
	}
	if err := writeLayoutEffect(ctx, tx, effect, targetTab.ID, version, layout, now); err != nil {
		return nil, err
	}
	if slices.Contains(effect.deletes, sessionRowKey{sessionTableWorkspaceTabs, sourceTab.ID}) {
		effect.afterCommit = func() { h.moveComposerCommentsLocked(sourceTab.ID, targetTab.ID) }
	}
	return effect, nil
}

// leaveTab tidies the tab whose pane paneID has just moved away: it deletes an
// emptied tab, else it closes the gap.
func leaveTab(ctx context.Context, tx *sql.Tx, tabID, paneID string, now time.Time) (*sessionEffect, error) {
	remaining, err := readTabPanes(ctx, tx, tabID)
	if err != nil {
		return nil, err
	}
	if len(remaining) == 0 {
		tabs, err := workspaceTabs(ctx, tx, tabID)
		if err != nil {
			return nil, err
		}
		return deleteTabEffect(ctx, tx, tabID, tabs, nil, now)
	}
	layout, version, err := readTabLayout(ctx, tx, tabID)
	if err != nil {
		return nil, err
	}
	effect := &sessionEffect{}
	if err := closePaneGap(ctx, tx, effect, paneID, remaining, layout, version, now); err != nil {
		return nil, err
	}
	return effect, nil
}
