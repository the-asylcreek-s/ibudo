import IbudoCore
import IbudoPaneRuntime
import Foundation
import Testing

@MainActor
struct PaneFocusReducerSwiftPMTests {
  @Test func testFocusingTerminalUpdatesFocusedAndLastTerminalLikePane() {
    var focus = WorkspaceTabFocusState()
    let panes = [
      PaneContentRecord(id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1")
    ]

    let result = PaneFocusReducer.focus("pane-1", in: panes, state: &focus)

    expectEqual(result, .focused("pane-1"))
    expectEqual(focus.selectedPaneContentID, "pane-1")
    expectEqual(focus.selectedPaneContentID, "pane-1")
    expectEqual(focus.lastFocusedTerminalLikePaneContentID, "pane-1")
    expectEqual(focus.focusHistory, ["pane-1"])
  }

  @Test func testSelectedPaneContentIDAliasesCompatibilityFocusedPaneStorage() {
    var focus = WorkspaceTabFocusState(selectedPaneContentID: "pane-1")

    expectEqual(focus.selectedPaneContentID, "pane-1")

    focus.selectedPaneContentID = "pane-2"

    expectEqual(focus.selectedPaneContentID, "pane-2")
    expectEqual(focus.selectedPaneContentID, "pane-2")
  }

  @Test func testFocusingNonTerminalKeepsLastTerminalLikePane() {
    var focus = WorkspaceTabFocusState(
      selectedPaneContentID: "pane-1",
      lastFocusedTerminalLikePaneContentID: "pane-1",
      focusHistory: ["pane-1"]
    )
    let panes = [
      PaneContentRecord(
        id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1"),
      PaneContentRecord(id: "pane-2", displayIndex: 2, kind: .browser, fallbackTitle: "Browser 2"),
    ]

    let result = PaneFocusReducer.focus("pane-2", in: panes, state: &focus)

    expectEqual(result, .focused("pane-2"))
    expectEqual(focus.selectedPaneContentID, "pane-2")
    expectEqual(focus.lastFocusedTerminalLikePaneContentID, "pane-1")
    expectEqual(focus.focusHistory, ["pane-2", "pane-1"])
  }

  @Test func testFocusingFilePreviewKeepsLastTerminalLikePane() throws {
    var focus = WorkspaceTabFocusState(
      selectedPaneContentID: "pane-terminal",
      lastFocusedTerminalLikePaneContentID: "pane-terminal",
      focusHistory: ["pane-terminal"]
    )
    let panes = [
      PaneContentRecord(
        id: "pane-terminal",
        displayIndex: 1,
        kind: .terminal,
        fallbackTitle: "Terminal 1"
      ),
      PaneContentRecord(
        id: "pane-preview",
        displayIndex: 2,
        kind: .filePreview,
        filePreviewContext: FilePreviewPaneContext(
          location: try LocalFileLocation(path: "/workspace/README.md")
        ),
        fallbackTitle: "Preview 2"
      ),
    ]

    let result = PaneFocusReducer.focus("pane-preview", in: panes, state: &focus)

    expectEqual(result, .focused("pane-preview"))
    expectEqual(focus.selectedPaneContentID, "pane-preview")
    expectEqual(focus.lastFocusedTerminalLikePaneContentID, "pane-terminal")
    expectEqual(focus.focusHistory, ["pane-preview", "pane-terminal"])
  }

  @Test func testFocusHistoryIsDeduplicatedAndBounded() {
    var focus = WorkspaceTabFocusState()
    let panes = (1...25).map {
      PaneContentRecord(
        id: PaneContentID("pane-\($0)"),
        displayIndex: $0,
        kind: .terminal,
        fallbackTitle: "Terminal \($0)"
      )
    }

    panes.forEach { pane in
      _ = PaneFocusReducer.focus(pane.id, in: panes, state: &focus)
    }
    _ = PaneFocusReducer.focus("pane-10", in: panes, state: &focus)

    expectEqual(focus.focusHistory.first, "pane-10")
    expectEqual(focus.focusHistory.count, 20)
    expectEqual(Set(focus.focusHistory).count, focus.focusHistory.count)
  }

  @Test func testPruneRestoresValidFocusedPaneAndTerminalLikePane() {
    var focus = WorkspaceTabFocusState(
      selectedPaneContentID: "pane-3",
      lastFocusedTerminalLikePaneContentID: "pane-2",
      focusHistory: ["pane-3", "pane-2", "pane-1"]
    )
    let panes = [
      PaneContentRecord(
        id: "pane-1", displayIndex: 1, kind: .terminal, fallbackTitle: "Terminal 1"),
      PaneContentRecord(id: "pane-4", displayIndex: 4, kind: .browser, fallbackTitle: "Browser 4"),
    ]

    let result = PaneFocusReducer.prune(in: panes, state: &focus)

    expectEqual(result, .restored("pane-1"))
    expectEqual(focus.selectedPaneContentID, "pane-1")
    expectEqual(focus.lastFocusedTerminalLikePaneContentID, "pane-1")
    expectEqual(focus.focusHistory, ["pane-1"])
  }

  @Test func testPruneClearsTerminalLikePaneWhenHistoryHasNoTerminalLikeSurvivor() {
    var focus = WorkspaceTabFocusState(
      selectedPaneContentID: "pane-browser",
      lastFocusedTerminalLikePaneContentID: "pane-closed",
      focusHistory: ["pane-browser", "pane-closed"]
    )
    let panes = [
      PaneContentRecord(
        id: "pane-browser", displayIndex: 1, kind: .browser, fallbackTitle: "Browser 1"),
      PaneContentRecord(
        id: "pane-never-focused", displayIndex: 2, kind: .terminal, fallbackTitle: "Terminal 2"),
    ]

    let result = PaneFocusReducer.prune(in: panes, state: &focus)

    expectEqual(result, .unchanged("pane-browser"))
    expectEqual(focus.selectedPaneContentID, "pane-browser")
    #expect(focus.lastFocusedTerminalLikePaneContentID == nil)
    expectEqual(focus.focusHistory, ["pane-browser"])
  }
}
