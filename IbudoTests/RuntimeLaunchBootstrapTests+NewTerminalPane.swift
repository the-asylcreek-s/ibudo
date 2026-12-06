import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testNewTerminalPaneAppendsToFocusedSlotStartsRuntimeAndClaimsFocus() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.split_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertTrue(runtime.workspaceTabStore.recordTerminalReportedCWD("/repo", for: "pane-2"))
    _ = try await runtime.dispatchBrowserOpen(
      ActionRequest(id: "browser.open_url"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "terminal.new_pane"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let selectedSlotID = try XCTUnwrap(tab.layoutState.selectedSlotID)
    let selectedSlot = try XCTUnwrap(
      tab.layoutState.slotRecords.first { $0.id == selectedSlotID }
    )
    let terminalPane = try XCTUnwrap(tab.paneContents.first { $0.id == "pane-4" })
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "terminal.new_pane")))
    XCTAssertEqual(selectedSlot.contentIDs, ["pane-2", "pane-3", "pane-4"])
    XCTAssertEqual(selectedSlot.selectedContentID, "pane-4")
    XCTAssertEqual(terminalPane.kind, .terminal)
    XCTAssertEqual(terminalPane.terminalContext?.requestedCWD, "/repo")
    XCTAssertEqual(tab.focusState.lastFocusedTerminalLikePaneContentID, "pane-4")
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-4")?.state,
      .pendingSurface
    )
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, "pane-4")
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      "pane-4"
    )
  }
}

extension RuntimeLaunchBootstrapTests {
  func testUUIDPaneContentIDGeneratorNamesFreshLaunchPanes() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      paneContentIDGenerator: .uuid()
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.split_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let paneIDs = try XCTUnwrap(runtime.workspaceTabStore.selectedTab).paneContents.map(\.id.rawValue)
    XCTAssertEqual(paneIDs.count, 2)
    XCTAssertEqual(Set(paneIDs).count, 2)
    XCTAssertTrue(paneIDs.allSatisfy { UUID(uuidString: $0) != nil }, "\(paneIDs)")
  }
}
