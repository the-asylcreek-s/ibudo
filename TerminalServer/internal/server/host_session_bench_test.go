package server

import (
	"fmt"
	"testing"
)

// realisticSessionSnapshot is one window with `workspaces` workspaces, each with
// three tabs of four terminal panes carrying a Swift-sized payload.
func realisticSessionSnapshot(workspaces int) sessionSnapshot {
	position := func(i int) *int { return &i }
	stamp := sessionRow{Payload: "{}", UpdatedAt: "t0"}
	snapshot := sessionSnapshot{
		Windows: []sessionWindow{{ID: "w", SelectedWorkspaceID: "ws0", sessionRow: stamp}},
	}
	for w := range workspaces {
		workspace := fmt.Sprintf("ws%d", w)
		snapshot.Workspaces = append(snapshot.Workspaces, sessionWorkspace{ID: workspace, WindowID: "w", Position: position(w), sessionRow: stamp})
		for tab := range 3 {
			tabID := fmt.Sprintf("%s-t%d", workspace, tab)
			snapshot.WorkspaceTabs = append(snapshot.WorkspaceTabs, sessionWorkspaceTab{ID: tabID, WindowID: "w", WorkspaceID: workspace, Position: position(tab), sessionRow: stamp})
			snapshot.LayoutSnapshots = append(snapshot.LayoutSnapshots, sessionLayout{WorkspaceTabID: tabID, LayoutVersion: 1, sessionRow: stamp})
			for pane := range 4 {
				snapshot.PaneTabs = append(snapshot.PaneTabs, sessionPaneTab{
					ID: fmt.Sprintf("%s-p%d", tabID, pane), WorkspaceTabID: tabID, Position: position(pane), Kind: "terminal",
					sessionRow: sessionRow{Payload: untitledPanePayload, UpdatedAt: "t0"},
				})
			}
		}
	}
	return snapshot
}

// BenchmarkCommitSession measures one committed session command (a pane rename)
// against a realistic multi-workspace session.
func BenchmarkCommitSession(b *testing.B) {
	// The suite-wide equivalence check re-reads every table.
	check := sessionCacheCheckForTesting
	sessionCacheCheckForTesting = nil
	defer func() { sessionCacheCheckForTesting = check }()
	h := sessionFixture(b)
	seedSession(b, h, realisticSessionSnapshot(8))
	b.ResetTimer()
	for i := range b.N {
		title := fmt.Sprintf("title %d", i)
		if _, code := runCommand(h, fmt.Sprintf("bench-%d", i), "pane.rename", renameArguments("ws3-t1-p2", title)); code != "" {
			b.Fatal(code)
		}
	}
}
