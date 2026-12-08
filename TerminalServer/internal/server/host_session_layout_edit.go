package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"slices"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/layout"
)

// pane.move_to_slot, pane.reorder_in_slot, pane.split_with_pane and
// layout.set_ratio edit a tab's layout. They write the layout row and the pane
// rows whose position changed, and nothing when the edit changes nothing.

type paneMoveToSlotArguments struct {
	PaneID       string `json:"paneID"`
	TargetSlotID string `json:"targetSlotID"`
	TargetIndex  *int   `json:"targetIndex"`
}

type paneReorderInSlotArguments struct {
	PaneID      string `json:"paneID"`
	TargetIndex *int   `json:"targetIndex"`
}

type paneSplitWithPaneArguments struct {
	PaneID       string `json:"paneID"`
	TargetSlotID string `json:"targetSlotID"`
	Edge         string `json:"edge"`
}

type layoutSetRatioArguments struct {
	WorkspaceTabID string   `json:"workspaceTabID"`
	BranchID       string   `json:"branchID"`
	Ratio          *float64 `json:"ratio"`
}

func paneMoveToSlot(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[paneMoveToSlotArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" || args.TargetSlotID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	index := layout.End
	if args.TargetIndex != nil {
		index = *args.TargetIndex
	}
	return editPaneLayout(ctx, tx, args.PaneID, now, func(state *layout.State) error {
		return state.MovePane(args.PaneID, args.TargetSlotID, index, now)
	})
}

func paneReorderInSlot(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[paneReorderInSlotArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" || args.TargetIndex == nil {
		return nil, sessionRefusal("invalid_request")
	}
	return editPaneLayout(ctx, tx, args.PaneID, now, func(state *layout.State) error {
		_, err := state.ReorderPane(args.PaneID, *args.TargetIndex, now)
		return err
	})
}

// paneSplitWithPane moves the pane into a new slot on one edge of the target slot.
func paneSplitWithPane(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[paneSplitWithPaneArguments](bytes.NewReader(arguments))
	if args == nil || args.PaneID == "" || args.TargetSlotID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	split := layout.Split{TargetSlotID: args.TargetSlotID, PaneID: args.PaneID, Axis: layout.AxisHorizontal}
	switch args.Edge {
	case "left":
		split.NewFirst = true
	case "right":
	case "up":
		split.Axis, split.NewFirst = layout.AxisVertical, true
	case "down":
		split.Axis = layout.AxisVertical
	default:
		return nil, sessionRefusal("invalid_request")
	}
	var err error
	if split.NewSlotID, err = h.mintSessionID(); err == nil {
		split.BranchID, err = h.mintSessionID()
	}
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	return editPaneLayout(ctx, tx, args.PaneID, now, func(state *layout.State) error {
		return state.SplitSlotWithPane(split, now)
	})
}

func layoutSetRatio(ctx context.Context, _ *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[layoutSetRatioArguments](bytes.NewReader(arguments))
	if args == nil || args.WorkspaceTabID == "" || args.BranchID == "" || args.Ratio == nil {
		return nil, sessionRefusal("invalid_request")
	}
	if err := requireTab(ctx, tx, args.WorkspaceTabID); err != nil {
		return nil, err
	}
	return editTabLayout(ctx, tx, args.WorkspaceTabID, now, func(state *layout.State) error {
		return state.SetRatio(args.BranchID, *args.Ratio)
	})
}

// editPaneLayout edits the layout of the tab the pane's row belongs to.
func editPaneLayout(ctx context.Context, tx *sql.Tx, paneID string, now time.Time, mutate func(*layout.State) error) (*sessionEffect, error) {
	pane, err := readSessionPane(ctx, tx, paneID)
	if err != nil {
		return nil, err
	}
	return editTabLayout(ctx, tx, pane.WorkspaceTabID, now, mutate)
}

// editTabLayout applies mutate to the tab's layout and writes the layout row and
// the renumbered pane positions. It writes nothing when the layout is unchanged.
func editTabLayout(ctx context.Context, tx *sql.Tx, tabID string, now time.Time, mutate func(*layout.State) error) (*sessionEffect, error) {
	panes, err := readTabPanes(ctx, tx, tabID)
	if err != nil {
		return nil, err
	}
	if len(panes) == 0 {
		return nil, sessionRefusal("invalid_layout")
	}
	layout, version, err := readTabLayout(ctx, tx, tabID)
	if err != nil {
		return nil, err
	}
	before, err := layout.Encode()
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	if err := mutate(&layout.LayoutState); err != nil {
		return nil, layoutEditRefusal(err)
	}
	rowIDs := make([]string, len(panes))
	for i, pane := range panes {
		rowIDs[i] = pane.ID
	}
	if layout.LayoutState.Validate(rowIDs) != nil {
		return nil, sessionRefusal("invalid_layout")
	}
	after, err := layout.Encode()
	if err != nil {
		return nil, sessionRefusal("internal_error")
	}
	if after == before {
		return nil, nil
	}
	effect := &sessionEffect{}
	if err := writePanePositions(ctx, tx, effect, panes, layoutPaneOrder(&layout.LayoutState, panes), now); err != nil {
		return nil, err
	}
	if err := writeLayoutEffect(ctx, tx, effect, tabID, version, layout, now); err != nil {
		return nil, err
	}
	return effect, nil
}

func layoutEditRefusal(err error) error {
	switch {
	case errors.Is(err, layout.ErrSlotNotFound):
		return sessionRefusal("slot_not_found")
	case errors.Is(err, layout.ErrBranchNotFound):
		return sessionRefusal("branch_not_found")
	}
	return sessionRefusal("invalid_layout")
}

// writePanePositions renumbers the panes to the given order and records the rows that changed.
func writePanePositions(ctx context.Context, tx *sql.Tx, effect *sessionEffect, panes []sessionPaneTab, order []string, now time.Time) error {
	stamp := activity.Timestamp(now)
	for position, id := range order {
		pane := panes[slices.IndexFunc(panes, func(p sessionPaneTab) bool { return p.ID == id })]
		if pane.Position != nil && *pane.Position == position {
			continue
		}
		pane.Position, pane.UpdatedAt = &position, stamp
		if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET position = ?, updated_at = ? WHERE id = ?", position, stamp, pane.ID); err != nil {
			return err
		}
		effect.upserts.PaneTabs = append(effect.upserts.PaneTabs, pane)
	}
	return nil
}
