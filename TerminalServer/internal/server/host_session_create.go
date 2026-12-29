package server

import (
	"bytes"
	"cmp"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"strings"
	"time"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/layout"
)

// tab.create and workspace.create add a tab or workspace with one terminal. The
// server mints the ids, except a tab id the client names, and writes rows only:
// the terminal process starts when an app first attaches. Selection is per Mac
// and never written here.

type tabCreateArguments struct {
	SourcePaneID string `json:"sourcePaneID"`
	Program      string `json:"program"`
	// TabID lets the sender recognise its tab in the batch, which precedes the reply.
	TabID string `json:"tabID"`
}

type workspaceCreateArguments struct {
	Name string `json:"name"`
}

func tabCreatePrepare(_ context.Context, h *hostServices, arguments json.RawMessage) (json.RawMessage, error) {
	args := decodeSessionRequest[tabCreateArguments](bytes.NewReader(arguments))
	if args == nil {
		return nil, sessionRefusal("invalid_request")
	}
	if args.Program != "" {
		if err := h.requireProgramFolder(args.Program); err != nil {
			return nil, err
		}
	}
	return arguments, nil
}

// tabCreate puts a new tab in the source pane's workspace: right after the
// source tab when the owner's policy says so, else at the end. Its terminal
// starts in the program's folder, else in the source pane's working folder. A
// program without a folder opened from an SSH pane gets an SSH pane instead.
func tabCreate(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[tabCreateArguments](bytes.NewReader(arguments))
	if args == nil || args.SourcePaneID == "" {
		return nil, sessionRefusal("invalid_request")
	}
	if args.TabID != "" {
		// Upper case only, as minted ids are, so two spellings cannot name two tabs.
		if !hostapi.ValidUUID(args.TabID) || args.TabID != strings.ToUpper(args.TabID) {
			return nil, sessionRefusal("invalid_request")
		}
		if err := requireTab(ctx, tx, args.TabID); err == nil {
			return nil, sessionRefusal("invalid_request")
		} else if !errors.Is(err, sessionRefusal("tab_not_found")) {
			return nil, err
		}
	}
	source, err := readSessionPane(ctx, tx, args.SourcePaneID)
	if errors.Is(err, sessionRefusal("pane_not_found")) {
		return nil, sessionRefusal("source_pane_not_found")
	}
	if err != nil {
		return nil, err
	}
	sourceTab, err := readSessionTab(ctx, tx, source.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	panes, err := readTabPanes(ctx, tx, source.WorkspaceTabID)
	if err != nil {
		return nil, err
	}
	var program *hostapi.Program
	var cwd string
	var launch *sshLaunch
	if args.Program != "" {
		found, folder, err := h.program(args.Program)
		if err != nil {
			return nil, err
		}
		program, cwd = &found, folder
		if folder == "" && source.Kind == "sshTerminal" {
			if launch, err = sshLaunchFromPane(ctx, h, tx, source); err != nil {
				return nil, err
			}
		}
	}
	if cwd == "" && launch == nil {
		var ok bool
		if cwd, ok = terminalCWD(h, panes, source); !ok {
			return nil, sessionRefusal("cwd_unavailable")
		}
	}
	var count, next int
	if err := tx.QueryRowContext(ctx, "SELECT COUNT(*), COALESCE(MAX(position), -1) + 1 FROM session_workspace_tabs WHERE workspace_id = ?",
		sourceTab.WorkspaceID).Scan(&count, &next); err != nil {
		return nil, err
	}
	ids, err := h.mintSessionIDs(3)
	if err != nil {
		return nil, err
	}
	created := newTab{
		windowID: sourceTab.WindowID, workspaceID: sourceTab.WorkspaceID, position: next,
		tabID: cmp.Or(args.TabID, ids[0]), paneID: ids[1], slotID: ids[2], cwd: cwd,
	}
	if launch != nil {
		created.ssh = launch.spec
	}
	effect := &sessionEffect{program: program}
	// A missing or invalid policy keeps the default, as for the last-pane exit.
	if policy, _ := loadTerminalPolicy(h.terminalPolicyPath); policy.NewTabPosition == newPositionAfterCurrent {
		tabs, err := readWorkspaceTabs(ctx, tx, sourceTab.WorkspaceID)
		if err != nil {
			return nil, err
		}
		// The source tab was read in this transaction, so it is always found.
		created.position = slices.IndexFunc(tabs, func(t sessionWorkspaceTab) bool { return t.ID == sourceTab.ID }) + 1
		ordered := slices.Insert(tabs, created.position, sessionWorkspaceTab{ID: created.tabID})
		if err := renumberTabs(ctx, tx, ordered, created.tabID, now, &effect.upserts); err != nil {
			return nil, err
		}
	}
	if err := created.write(ctx, tx, fmt.Sprintf("Tab %d", count+1), now, &effect.upserts); err != nil {
		return nil, err
	}
	effect.created = map[string]string{"tabID": created.tabID, "paneID": created.paneID, "slotID": created.slotID}
	if launch != nil {
		if err := launch.start(ctx, h, tx, effect, now); err != nil {
			return nil, err
		}
	}
	return effect, nil
}

// workspaceCreate appends a workspace to the first workspace's window.
func workspaceCreate(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
	args := decodeSessionRequest[workspaceCreateArguments](bytes.NewReader(arguments))
	if args == nil {
		return nil, sessionRefusal("invalid_request")
	}
	var windowID string
	err := tx.QueryRowContext(ctx, "SELECT window_id FROM session_workspaces ORDER BY position, id LIMIT 1").Scan(&windowID)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, sessionRefusal("window_not_found")
	}
	if err != nil {
		return nil, err
	}
	var count, position int
	if err := tx.QueryRowContext(ctx, "SELECT COUNT(*), COALESCE(MAX(position), -1) + 1 FROM session_workspaces WHERE window_id = ?", windowID).Scan(&count, &position); err != nil {
		return nil, err
	}
	name := strings.TrimSpace(args.Name)
	if name == "" {
		name = fmt.Sprintf("Workspace %d", count+1)
	}
	home, err := h.userHomeDir()
	if err != nil || home == "" {
		return nil, sessionRefusal("cwd_unavailable")
	}
	ids, err := h.mintSessionIDs(4)
	if err != nil {
		return nil, err
	}
	effect := &sessionEffect{}
	if err := insertSessionWorkspace(ctx, tx, windowID, ids[0], ids[1], name, position, false, now, &effect.upserts); err != nil {
		return nil, err
	}
	created := newTab{windowID: windowID, workspaceID: ids[0], tabID: ids[1], paneID: ids[2], slotID: ids[3], cwd: home}
	if err := created.write(ctx, tx, "Tab 1", now, &effect.upserts); err != nil {
		return nil, err
	}
	effect.created = map[string]string{"workspaceID": ids[0], "tabID": created.tabID, "paneID": created.paneID, "slotID": created.slotID}
	return effect, nil
}

func insertSessionWorkspace(ctx context.Context, tx *sql.Tx, windowID, workspaceID, tabID, name string, position int, isDefault bool, now time.Time, upserts *sessionSnapshot) error {
	stamp := layout.Timestamp(now)
	payload, err := encodeJSON(map[string]any{
		"version": 1, "workspaceID": workspaceID, "name": name, "isDefault": isDefault,
		"selectedWorkspaceTabID": tabID, "createdAt": stamp, "updatedAt": stamp,
	})
	if err != nil {
		return sessionRefusal("internal_error")
	}
	workspace := sessionWorkspace{ID: workspaceID, WindowID: windowID, Position: &position,
		sessionRow: sessionRow{Payload: string(payload), UpdatedAt: activity.Timestamp(now)}}
	if _, err := tx.ExecContext(ctx, "INSERT INTO session_workspaces (id, window_id, position, payload, updated_at) VALUES (?, ?, ?, ?, ?)",
		workspace.ID, workspace.WindowID, position, workspace.Payload, workspace.UpdatedAt); err != nil {
		return err
	}
	upserts.Workspaces = append(upserts.Workspaces, workspace)
	return nil
}

// newTab is a tab with one terminal pane in one slot.
type newTab struct {
	windowID, workspaceID, tabID, paneID, slotID, cwd string
	position                                          int
	selectSlot                                        bool
	// ssh makes the pane an SSH terminal, which has no cwd.
	ssh *sshPaneSpec
}

// write inserts the tab, pane and layout rows and appends them to upserts.
func (n newTab) write(ctx context.Context, tx *sql.Tx, title string, now time.Time, upserts *sessionSnapshot) error {
	stamp, layoutStamp := activity.Timestamp(now), layout.Timestamp(now)
	// Swift decodes these dates as ISO 8601 without fractions.
	tabPayload, err := encodeJSON(map[string]any{
		"version": 2, "workspaceID": n.workspaceID, "workspaceTabID": n.tabID, "generatedTitle": title,
		"selectedPaneContentID": n.paneID, "lastFocusedTerminalLikePaneContentID": n.paneID, "focusHistory": []string{n.paneID},
		"sidebarState": map[string]any{"activeMode": "files", "isVisible": false, "modeWidths": map[string]float64{}},
		"createdAt":    layoutStamp, "updatedAt": layoutStamp,
	})
	if err != nil {
		return sessionRefusal("internal_error")
	}
	kind, paneTitle, contextKey, paneContext := "terminal", "Terminal 1", "terminalContext", terminalPaneContext(n.cwd)
	if n.ssh != nil {
		kind, paneTitle, contextKey, paneContext = "sshTerminal", n.ssh.title, "sshTerminalContext", n.ssh.context
	}
	panePayload, err := encodePanePayload(&paneCreateArguments{WorkspaceTabID: n.tabID, Kind: kind}, n.paneID, paneTitle, contextKey, paneContext)
	if err != nil {
		return sessionRefusal("internal_error")
	}
	layout := layout.Payload{Version: layout.Version, WorkspaceTabID: n.tabID, LayoutState: layout.State{
		Version: layout.Version, Root: layout.Node{Kind: layout.KindLeaf, SlotID: n.slotID},
		SlotRecords: []layout.Slot{{ContentIDs: []string{n.paneID}, CreatedAt: layoutStamp, ID: n.slotID, UpdatedAt: layoutStamp}},
	}}
	if n.selectSlot {
		layout.LayoutState.SelectedSlotID = &n.slotID
		layout.LayoutState.SlotRecords[0].SelectedContentID = &n.paneID
	}
	if layout.LayoutState.Validate([]string{n.paneID}) != nil {
		return sessionRefusal("invalid_layout")
	}
	layoutJSON, err := layout.Encode()
	if err != nil {
		return sessionRefusal("internal_error")
	}
	paneRow := 0
	tab := sessionWorkspaceTab{ID: n.tabID, WindowID: n.windowID, WorkspaceID: n.workspaceID, Position: &n.position,
		sessionRow: sessionRow{Payload: string(tabPayload), UpdatedAt: stamp}}
	pane := sessionPaneTab{ID: n.paneID, WorkspaceTabID: n.tabID, Position: &paneRow, Kind: kind,
		sessionRow: sessionRow{Payload: panePayload, UpdatedAt: stamp}}
	row := sessionLayout{WorkspaceTabID: n.tabID, LayoutVersion: layout.Version, sessionRow: sessionRow{Payload: layoutJSON, UpdatedAt: stamp}}
	for _, statement := range []struct {
		query string
		args  []any
	}{
		{"INSERT INTO session_workspace_tabs (id, window_id, workspace_id, position, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
			[]any{tab.ID, tab.WindowID, tab.WorkspaceID, n.position, tab.Payload, tab.UpdatedAt}},
		{"INSERT INTO session_pane_tabs (id, workspace_tab_id, position, kind, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
			[]any{pane.ID, pane.WorkspaceTabID, paneRow, pane.Kind, pane.Payload, pane.UpdatedAt}},
		{"INSERT INTO session_layout_snapshots (workspace_tab_id, layout_version, payload, updated_at) VALUES (?, ?, ?, ?)",
			[]any{row.WorkspaceTabID, row.LayoutVersion, row.Payload, row.UpdatedAt}},
	} {
		if _, err := tx.ExecContext(ctx, statement.query, statement.args...); err != nil {
			return err
		}
	}
	upserts.WorkspaceTabs = append(upserts.WorkspaceTabs, tab)
	upserts.PaneTabs = append(upserts.PaneTabs, pane)
	upserts.LayoutSnapshots = append(upserts.LayoutSnapshots, row)
	return nil
}
