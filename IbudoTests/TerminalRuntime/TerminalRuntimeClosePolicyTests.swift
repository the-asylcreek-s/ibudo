import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class TerminalRuntimeClosePolicyTests: XCTestCase {
  func testTerminalCloseAllowedDestroysHandleThenRemovesPane() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    let result = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])
  }

  func testTerminalCloseRequiringConfirmationDoesNotDestroyOrRemovePane() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-1"] = .requiresConfirmation(Self.prompt(id: "close-pane-1"))
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    let result = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .requiresConfirmation(Self.prompt(id: "close-pane-1")))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
  }

  func testSSHTerminalCloseRequiringConfirmationDoesNotDestroyOrRemovePane() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-1"] = .requiresConfirmation(Self.prompt(id: "close-ssh-pane-1"))
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)

    let result = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .requiresConfirmation(Self.prompt(id: "close-ssh-pane-1")))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
  }

  func testConfirmedSSHTerminalCloseDestroysHandleThenRemovesPane() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-1"] = .requiresConfirmation(Self.prompt(id: "close-ssh-pane-1"))
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)

    _ = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let result = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      confirmation: .confirmed("close-ssh-pane-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), ["pane-1", "pane-1"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])
  }

  func testTerminalCloseRequiringConfirmationRecordsTerminalActivityEvent() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-1"] = .requiresConfirmation(Self.prompt(id: "close-pane-1"))
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    _ = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let event = try Self.terminalEvent(
      "terminal.close.confirmation_required",
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.status, .blocked)
    XCTAssertEqual(event.actionID, "pane.close")
    XCTAssertEqual(event.diagnosticCode, "terminal_close_requires_confirmation")
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.context.paneID, "pane-1")
    XCTAssertEqual(event.context.paneKind, .terminal)
    XCTAssertEqual(event.context.scopeType, .pane)
    XCTAssertEqual(event.context.scopeID, "pane-1")
    XCTAssertNil(event.metadata["terminal_output"])
    XCTAssertNil(event.metadata["byte_stream"])
    XCTAssertNil(event.metadata["environment"])
    XCTAssertNil(event.metadata["GITHUB_TOKEN"])
  }

  func testSSHTerminalCloseRequiringConfirmationRecordsSSHActivityEvent() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-1"] = .requiresConfirmation(Self.prompt(id: "close-ssh-pane-1"))
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)

    _ = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let event = try Self.activityEvent(
      "terminal.close.confirmation_required",
      category: .ssh,
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.category, .ssh)
    XCTAssertEqual(event.status, .blocked)
    XCTAssertEqual(event.actionID, "pane.close")
    XCTAssertEqual(event.diagnosticCode, "terminal_close_requires_confirmation")
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.context.paneID, "pane-1")
    XCTAssertEqual(event.context.paneKind, .sshTerminal)
    XCTAssertEqual(event.context.scopeType, .pane)
    XCTAssertEqual(event.context.scopeID, "pane-1")
    XCTAssertNil(event.context.cwd)
    XCTAssertNil(event.metadata["requested_cwd"])
    XCTAssertNil(event.metadata["reported_cwd"])
    XCTAssertNil(event.metadata["effective_cwd"])
  }

  func testLastPaneCloseRejectionDoesNotTouchTerminalRuntime() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = try Self.selectedSurface(runtime)

    let result = PaneActionHandlers.dispatchClose(
      target: PaneActionTarget(tabID: "tab-1", paneID: "pane-1", paneIDWasRequested: true),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      store: runtime.workspaceTabStore,
      terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      confirmation: .none,
      claimPaneKeyboardFocus: nil,
      isPaneKeyboardFocused: nil,
      surfaceForTab: runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for:)
    )

    XCTAssertEqual(
      result,
      ActionDispatchResult.unavailable(
        ActionUnavailable(
          reason: "Cannot close the last pane.",
          diagnosticCode: "last_pane_rejected"
        ))
    )
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.state, .running)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-1"])
  }

  func testConfirmedTerminalCloseRetryDestroysHandleExactlyOnceThenRemovesPane() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-1"] = .requiresConfirmation(Self.prompt(id: "close-pane-1"))
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    let firstResult = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let retryResult = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      confirmation: .confirmed("close-pane-1")
    )

    XCTAssertEqual(firstResult, .requiresConfirmation(Self.prompt(id: "close-pane-1")))
    XCTAssertEqual(retryResult, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), ["pane-1", "pane-1"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])
  }

  func testVisiblePaneCloseRequestReturnsDynamicConfirmationWithoutRetry() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-1"] = .requiresConfirmation(Self.prompt(id: "close-pane-1"))
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    let result = surface.requestCloseFromBonsplitTabChrome(paneContentID: "pane-1")

    XCTAssertEqual(result, .requiresConfirmation(Self.prompt(id: "close-pane-1")))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason),
      [.userRequested]
    )
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
    XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.state, .running)
  }

  func testVisiblePaneCloseRequestRetriesAfterConfirmation() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-1"] = .requiresConfirmation(Self.prompt(id: "close-pane-1"))
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    surface.confirmAction = { prompt, _ in
      XCTAssertEqual(prompt.id, "close-pane-1")
      return true
    }
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    let result = surface.requestCloseFromBonsplitTabChrome(paneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason),
      [.userRequested, .userConfirmed("close-pane-1")]
    )
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])
  }

  func testActionCloseFocusesHistorySelectedSurvivorRuntime() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)

    let splitRightResult: PaneSurfaceOperationResult = surface.performSplitRight(
      targetPaneContentID: "pane-1"
    )
    XCTAssertEqual(splitRightResult, .succeeded)

    let splitDownResult: PaneSurfaceOperationResult = surface.performSplitDown(
      targetPaneContentID: "pane-2"
    )
    XCTAssertEqual(splitDownResult, .succeeded)

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let closeResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.close",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-2"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(closeResult, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))

    await Self.flushMainQueue()

    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-3")
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, "pane-3")

    let survivingTabID = try XCTUnwrap(surface.tabID(for: "pane-3"))
    let survivingPaneID = try XCTUnwrap(surface.paneID(for: "pane-3"))
    let request = try XCTUnwrap(surface.renderRequest(for: survivingTabID, in: survivingPaneID))
    XCTAssertTrue(request.isKeyboardFocused)
  }

  func testTabChromeCloseFocusesHistorySelectedSurvivorRuntime() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)

    let splitRightResult: PaneSurfaceOperationResult = surface.performSplitRight(
      targetPaneContentID: "pane-1"
    )
    XCTAssertEqual(splitRightResult, .succeeded)

    let splitDownResult: PaneSurfaceOperationResult = surface.performSplitDown(
      targetPaneContentID: "pane-2"
    )
    XCTAssertEqual(splitDownResult, .succeeded)

    XCTAssertEqual(
      surface.requestFocusFromBonsplitTabClick(paneContentID: "pane-2"),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
    )

    let closeResult = surface.requestCloseFromBonsplitTabChrome(paneContentID: "pane-2")

    XCTAssertEqual(closeResult, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))

    await Self.flushMainQueue()

    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-3")
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, "pane-3")

    let survivingTabID = try XCTUnwrap(surface.tabID(for: "pane-3"))
    let survivingPaneID = try XCTUnwrap(surface.paneID(for: "pane-3"))
    let request = try XCTUnwrap(surface.renderRequest(for: survivingTabID, in: survivingPaneID))
    XCTAssertTrue(request.isKeyboardFocused)
  }

  func testMismatchedConfirmationIDDoesNotCloseTerminalPane() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-1"] = .requiresConfirmation(Self.prompt(id: "close-pane-1"))
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    let firstResult = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let retryResult = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      confirmation: .confirmed("different-close")
    )

    XCTAssertEqual(firstResult, .requiresConfirmation(Self.prompt(id: "close-pane-1")))
    XCTAssertEqual(retryResult, .requiresConfirmation(Self.prompt(id: "close-pane-1")))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
  }

  func testShellExitBypassesConfirmationAndClosesNonLastPane() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    adapter.closeResults["pane-1"] = .requiresConfirmation(Self.prompt(id: "close-pane-1"))
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    runtime.terminalProcessDidExit("pane-1", status: .exited(code: 0))

    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])
    XCTAssertEqual(Self.surfacePaneContentIDs(surface), ["pane-2"])

    let event = try Self.terminalEvent(
      "terminal.process_exit.closed_pane",
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.status, .succeeded)
    XCTAssertEqual(event.diagnosticCode, "process_exit_closed_pane")
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.context.paneID, "pane-1")
    XCTAssertEqual(event.context.paneKind, .terminal)
    XCTAssertEqual(event.context.scopeType, .pane)
    XCTAssertEqual(event.context.scopeID, "pane-1")
    XCTAssertEqual(event.metadata["exit_kind"], .string("exited"))
    XCTAssertEqual(event.metadata["exit_code"], .number(0))
  }

  func testShellExitWithRealChildExitReportRecordsExitSourceAndRuntime() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    runtime.terminalProcessDidExit(
      "pane-1",
      report: TerminalProcessExitReport(
        status: .exited(code: 42),
        runtimeDurationNanos: 1_250_000_000,
        source: .ghosttyChildExited
      )
    )

    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])

    let event = try Self.terminalEvent(
      "terminal.process_exit.closed_pane",
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.metadata["exit_kind"], .string("exited"))
    XCTAssertEqual(event.metadata["exit_code"], .number(42))
    XCTAssertEqual(event.metadata["exit_status_source"], .string("ghostty.child_exited"))
    XCTAssertEqual(event.metadata["exit_runtime_ms"], .number(1250))
  }

  func testShellExitWithUnknownStatusRecordsDiagnosticMetadata() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    runtime.terminalProcessDidExit(
      "pane-1",
      report: .unknown(source: .ghosttyCloseWithoutExitMetadata)
    )

    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])

    let event = try Self.terminalEvent(
      "terminal.process_exit.closed_pane",
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.metadata["exit_kind"], .string("unknown"))
    XCTAssertEqual(
      event.metadata["exit_status_source"],
      .string("ghostty.close_without_exit_metadata")
    )
    XCTAssertNil(event.metadata["exit_code"])
    XCTAssertNil(event.metadata["exit_signal"])
    XCTAssertNil(event.metadata["exit_runtime_ms"])
  }

  func testShellExitClosesNonLastPaneBeforeDestroyingExitedHost() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    adapter.onDestroy = { paneContentID in
      guard paneContentID == "pane-1" else {
        return
      }
      XCTAssertEqual(Self.surfacePaneContentIDs(surface), ["pane-2"])
    }

    runtime.terminalProcessDidExit("pane-1", status: .exited(code: 0))

    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
  }

  func testShellExitFromSelectedSameSlotTerminalLeavesSurvivingTabRenderable() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    XCTAssertEqual(
      surface.performMoveToSlot(paneContentID: "pane-2", targetSlotID: "slot-1", targetIndex: nil),
      .succeeded
    )
    XCTAssertEqual(surface.performFocus(paneContentID: "pane-2"), .succeeded)
    surface.suppressProgrammaticSplitGeometryUntil = nil

    runtime.terminalProcessDidExit("pane-2", status: .exited(code: 0))

    let survivingTabID = try XCTUnwrap(surface.tabID(for: "pane-1"))
    let survivingPaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    let renderRequest = try XCTUnwrap(
      surface.renderRequest(for: survivingTabID, in: survivingPaneID))
    XCTAssertEqual(renderRequest.paneContentID, "pane-1")
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.layoutState.slotRecords.first?.contentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-1"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-2"])

    let event = try Self.terminalEvent(
      "terminal.process_exit.closed_pane",
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.context.paneID, "pane-2")
  }

  func testShellExitFromNestedSplitLeavesSiblingSplitRenderable() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    XCTAssertEqual(surface.performSplitDown(targetPaneContentID: "pane-2"), .succeeded)
    surface.suppressProgrammaticSplitGeometryUntil = nil

    runtime.terminalProcessDidExit("pane-3", status: .exited(code: 0))

    try Self.assertRenderable("pane-1", in: surface)
    try Self.assertRenderable("pane-2", in: surface)
    XCTAssertNil(surface.tabID(for: "pane-3"))
    XCTAssertNil(surface.paneID(for: "pane-3"))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-2"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-3"])

    let event = try Self.terminalEvent(
      "terminal.process_exit.closed_pane",
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.context.paneID, "pane-3")
  }

  func testShellExitReassertsCurrentSelectedTerminalFocusAfterCloseSettles() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    XCTAssertEqual(surface.performSplitDown(targetPaneContentID: "pane-2"), .succeeded)

    runtime.terminalProcessDidExit("pane-3", status: .exited(code: 0))
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-2"])

    let focusResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(focusResult, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))

    await Self.flushMainQueue()

    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-2", "pane-1", "pane-1"])
  }

  func testShellExitFocusesHistorySelectedSurvivorRenderRequest() async throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    XCTAssertEqual(surface.performSplitDown(targetPaneContentID: "pane-2"), .succeeded)

    runtime.terminalProcessDidExit("pane-3", status: .exited(code: 0))

    await Self.flushMainQueue()

    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, "pane-2")

    let survivingTabID = try XCTUnwrap(surface.tabID(for: "pane-2"))
    let survivingPaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))
    let request = try XCTUnwrap(surface.renderRequest(for: survivingTabID, in: survivingPaneID))
    XCTAssertTrue(request.isKeyboardFocused)
  }

  func testShellExitReplacesLastPaneWithFreshTerminalForNewTerminalPolicy() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)

    runtime.terminalProcessDidExit("pane-1", status: .exited(code: 0))

    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])
    XCTAssertEqual(Self.surfacePaneContentIDs(surface), ["pane-2"])
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, "/tmp/ibudo-close-policy")

    let event = try Self.terminalEvent(
      "terminal.process_exit.replaced_pane",
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.status, .succeeded)
    XCTAssertEqual(event.diagnosticCode, "process_exit_replaced_pane")
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.context.paneID, "pane-1")
    XCTAssertEqual(event.context.paneKind, .terminal)
    XCTAssertEqual(event.context.cwd, "/tmp/ibudo-close-policy")
    XCTAssertEqual(event.metadata["replacement_pane_id"], .string("pane-2"))
  }

  func testProcessExitActivityIncludesEffectiveCWDAndExitSource() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    let reportedCWD = try Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: reportedCWD) }

    adapter.emitMetadata("pane-1", .workingDirectory(reportedCWD.path))
    runtime.terminalProcessDidExit(
      "pane-1",
      report: .ghosttyChildExited(code: 7, runtimeMilliseconds: 250)
    )

    XCTAssertEqual(Self.surfacePaneContentIDs(surface), ["pane-2"])
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, reportedCWD.path)

    let event = try Self.terminalEvent(
      "terminal.process_exit.replaced_pane",
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.context.cwd, reportedCWD.path)
    XCTAssertEqual(event.metadata["requested_cwd"], .string("/tmp/ibudo-close-policy"))
    XCTAssertEqual(event.metadata["reported_cwd"], .string(reportedCWD.path))
    XCTAssertEqual(event.metadata["effective_cwd"], .string(reportedCWD.path))
    XCTAssertEqual(event.metadata["exit_status_source"], .string("ghostty.child_exited"))
    XCTAssertEqual(event.metadata["exit_code"], .number(7))
    XCTAssertEqual(event.metadata["exit_runtime_ms"], .number(250))
  }

  func testProcessExitCWDAndReportMetadataIsRecordedForEveryOutcome() throws {
    try Self.assertProcessExitMetadataForOutcome(
      "terminal.process_exit.closed_pane",
      report: .ghosttyChildExited(code: 3, runtimeMilliseconds: 12),
      trigger: { runtime, _ in
        let surface = try Self.selectedSurface(runtime)
        XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
        runtime.terminalProcessDidExit(
          "pane-1",
          report: .ghosttyChildExited(code: 3, runtimeMilliseconds: 12)
        )
      },
      assertReportMetadata: { event in
        XCTAssertEqual(event.metadata["exit_kind"], .string("exited"))
        XCTAssertEqual(event.metadata["exit_code"], .number(3))
        XCTAssertEqual(event.metadata["exit_runtime_ms"], .number(12))
      }
    )

    try Self.assertProcessExitMetadataForOutcome(
      "terminal.process_exit.closed_workspace_tab",
      report: TerminalProcessExitReport(
        status: .signaled(signal: 15),
        runtimeDurationNanos: 34_000_000,
        source: .ghosttyChildExited
      ),
      lastPaneExitPolicy: .closeWorkspaceTab,
      trigger: { runtime, _ in
        _ = runtime.actionDispatcher.dispatch(
          ActionRequest(id: "workspace_tab.create"),
          context: runtime.currentActionContext(focusedWindowID: "window-1")
        )
        runtime.terminalProcessDidExit(
          "pane-1",
          report: TerminalProcessExitReport(
            status: .signaled(signal: 15),
            runtimeDurationNanos: 34_000_000,
            source: .ghosttyChildExited
          )
        )
      },
      assertReportMetadata: { event in
        XCTAssertEqual(event.metadata["exit_kind"], .string("signaled"))
        XCTAssertEqual(event.metadata["exit_signal"], .number(15))
        XCTAssertEqual(event.metadata["exit_runtime_ms"], .number(34))
      }
    )

    try Self.assertProcessExitMetadataForOutcome(
      "terminal.process_exit.preserved_last_workspace_tab",
      report: .unknown(source: .ghosttyCloseWithoutExitMetadata),
      lastPaneExitPolicy: .closeWorkspaceTab,
      trigger: { runtime, _ in
        runtime.terminalProcessDidExit(
          "pane-1",
          report: .unknown(source: .ghosttyCloseWithoutExitMetadata)
        )
      },
      assertReportMetadata: { event in
        XCTAssertEqual(event.metadata["exit_kind"], .string("unknown"))
        XCTAssertNil(event.metadata["exit_code"])
        XCTAssertNil(event.metadata["exit_signal"])
        XCTAssertNil(event.metadata["exit_runtime_ms"])
      }
    )

    try Self.assertProcessExitMetadataForOutcome(
      "terminal.surface_sync.failed",
      report: .ghosttyChildExited(code: 9, runtimeMilliseconds: 5),
      trigger: { runtime, _ in
        let surface = try Self.selectedSurface(runtime)
        XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
        runtime.bonsplitWorkspaceTabSurfaceRegistry.unregisterMissing(activeTabIDs: [])
        runtime.terminalProcessDidExit(
          "pane-1",
          report: .ghosttyChildExited(code: 9, runtimeMilliseconds: 5)
        )
      },
      assertReportMetadata: { event in
        XCTAssertEqual(event.metadata["exit_kind"], .string("exited"))
        XCTAssertEqual(event.metadata["exit_code"], .number(9))
        XCTAssertEqual(event.metadata["exit_runtime_ms"], .number(5))
      }
    )
  }

  func testShellExitReplacesLastPaneBeforeDestroyingExitedHost() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    adapter.onDestroy = { paneContentID in
      guard paneContentID == "pane-1" else {
        return
      }
      XCTAssertEqual(Self.surfacePaneContentIDs(surface), ["pane-2"])
    }

    runtime.terminalProcessDidExit("pane-1", status: .exited(code: 0))

    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
  }

  func testShellExitFromLastSSHTerminalCreatesFreshLocalTerminalFallback() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-close-policy"
    )
    _ = store.replacePaneContent(
      "pane-1",
      with: PaneContentRecord(
        id: "pane-1",
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
        fallbackTitle: "ssh"
      ),
      in: "tab-1"
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: "/tmp/ibudo-close-policy"
    )
    bootstrap.prepareExistingTerminals(in: store)
    let router = TerminalExitRouter(
      store: store,
      registry: registry,
      bootstrap: bootstrap,
      bonsplitSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry(),
      lastPaneExitPolicy: .newTerminal,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      focusPane: { paneID, _ in
        registry.focus(paneID)
      }
    )

    router.handleExit(paneContentID: "pane-1", status: .exited(code: 0))

    XCTAssertEqual(adapter.sshPrepareRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-2"])
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.kind), [.terminal])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
  }

  func testSSHTerminalProcessExitDoesNotRecordLocalCWDMetadata() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let paneID = try XCTUnwrap(tab.paneContents.first?.id)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
      fallbackTitle: "ssh prod"
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tab.id),
      .replaced(oldPaneContentID: paneID, newPaneContentID: paneID)
    )
    runtime.terminalRuntimeBootstrap.prepare(sshPane, in: tab.id)

    runtime.terminalProcessDidExit(paneID, status: .exited(code: 0))

    let event = try Self.activityEvent(
      "terminal.process_exit.replaced_pane",
      category: .ssh,
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.category, .ssh)
    XCTAssertEqual(event.context.paneKind, .sshTerminal)
    XCTAssertNil(event.context.cwd)
    XCTAssertNil(event.metadata["requested_cwd"])
    XCTAssertNil(event.metadata["reported_cwd"])
    XCTAssertNil(event.metadata["effective_cwd"])
  }

  func testSSHTerminalSurfaceSyncFailureRecordsSSHActivityContext() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)

    runtime.bonsplitWorkspaceTabSurfaceRegistry.unregisterMissing(activeTabIDs: [])
    runtime.terminalProcessDidExit("pane-1", status: .exited(code: 0))

    let event = try Self.activityEvent(
      "terminal.surface_sync.failed",
      category: .ssh,
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.category, .ssh)
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.context.paneID, "pane-1")
    XCTAssertEqual(event.context.paneKind, .sshTerminal)
    XCTAssertEqual(event.context.scopeType, .pane)
    XCTAssertEqual(event.context.scopeID, "pane-1")
    XCTAssertEqual(event.diagnosticCode, "missing_pane_surface")
  }

  func testPrepareExistingTerminalsCanDeferRestoredSessionLaunches() {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-close-policy"
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: "/tmp/ibudo-close-policy"
    )

    bootstrap.prepareExistingTerminals(in: store, launchMode: .deferRestoredSession)

    XCTAssertEqual(adapter.prepareRequests, [])
  }

  func testWorkspaceTabCloseDestroysAllTerminalHandlesInClosedTab() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-2"), .succeeded)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-2")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-2", "pane-3"])
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1"])
  }

  func testWorkspaceTabCloseDestroysSSHTerminalHandlesInClosedTab() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    try Self.replacePaneWithSSHTerminal("pane-2", in: runtime)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-2")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-2"])
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1"])
  }

  func testWorkspaceTabCloseLastTabRejectionDoesNotDestroyTerminalHandle() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-1")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last workspace tab.",
          diagnosticCode: "last_workspace_tab"
        ))
    )
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-1")?.state, .running)
  }

  func testCloseWorkspaceTabPolicyClosesExitedTabWhenAnotherTabRemains() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter, lastPaneExitPolicy: .closeWorkspaceTab)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1", "tab-2"])

    runtime.terminalProcessDidExit("pane-2", status: .exited(code: 0))

    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-2"])
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-1")

    let event = try Self.terminalEvent(
      "terminal.process_exit.closed_workspace_tab",
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.status, .succeeded)
    XCTAssertEqual(event.diagnosticCode, "process_exit_closed_workspace_tab")
    XCTAssertEqual(event.context.workspaceTabID, "tab-2")
    XCTAssertEqual(event.context.paneID, "pane-2")
    XCTAssertEqual(event.context.scopeType, .tab)
    XCTAssertEqual(event.context.scopeID, "tab-2")
  }

  func testCloseWorkspaceTabPolicyRefreshesProjectionAfterShellExit() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    var projection: WorkspaceTabActionContextProjection?
    var mutations: [WorkspaceTabStoreMutationNotification] = []
    let runtime = try Self.runtime(
      adapter: adapter,
      lastPaneExitPolicy: .closeWorkspaceTab,
      workspaceTabMutationObserver: { mutation in
        mutations.append(mutation)
        projection?.refresh()
      }
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    projection = WorkspaceTabActionContextProjection(workspaceTabStore: runtime.workspaceTabStore)
    XCTAssertEqual(projection?.model.tabs.map(\.id), ["tab-1", "tab-2"])

    runtime.terminalProcessDidExit("pane-2", status: .exited(code: 0))

    XCTAssertEqual(projection?.model.tabs.map(\.id), ["tab-1"])
    XCTAssertEqual(
      mutations.map(\.workspaceTabAction),
      [
        ActionRequest(
          id: "workspace_tab.close",
          payload: ["workspace_tab_id": .string("tab-2")]
        )
      ]
    )
  }

  func testCloseWorkspaceTabPolicyWritesDurableSessionOnceAfterShellExit() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try Self.runtime(
      adapter: adapter,
      lastPaneExitPolicy: .closeWorkspaceTab,
      lineSink: lines.enqueue
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    runtime.terminalProcessDidExit(
      "pane-2",
      report: .ghosttyChildExited(code: 3, runtimeMilliseconds: 25)
    )

    XCTAssertEqual(Self.sessionWriteTraces(in: lines).count, 1)
    let rows = try SessionStore(database: runtime.database).currentSessionRows()
    XCTAssertEqual(rows.workspaceTabs.map(\.id), ["tab-1"])
    XCTAssertFalse(Self.sessionPayload(rows).contains("exit_code"))
    XCTAssertFalse(Self.sessionPayload(rows).contains("runtimeMilliseconds"))
  }

  func testCloseExitedPaneWritesDurableSessionOnceAfterShellExit() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try Self.runtime(adapter: adapter, lineSink: lines.enqueue)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    runtime.terminalProcessDidExit(
      "pane-2",
      report: .ghosttyChildExited(code: 4, runtimeMilliseconds: 30)
    )

    XCTAssertEqual(Self.sessionWriteTraces(in: lines).count, 1)
    let rows = try SessionStore(database: runtime.database).currentSessionRows()
    XCTAssertEqual(rows.paneTabs.map(\.id), ["pane-1"])
    XCTAssertFalse(Self.sessionPayload(rows).contains("exit_code"))
    XCTAssertFalse(Self.sessionPayload(rows).contains("runtimeMilliseconds"))
  }

  func testCloseExitedPaneSuppressesSurfaceObservationBeforeDurableSessionWrite() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let lines = InMemoryTraceLineSink()
    let scheduler = ClosePolicySessionPersistenceScheduler()
    let runtime = try Self.runtime(
      adapter: adapter,
      lineSink: lines.enqueue,
      sessionPersistenceScheduler: scheduler
    )
    let surface = try Self.selectedSurfaceWithSessionCallbacks(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    scheduler.runScheduled()
    let baselineWriteCount = Self.sessionWriteTraces(in: lines).count

    runtime.terminalProcessDidExit(
      "pane-2",
      report: .ghosttyChildExited(code: 4, runtimeMilliseconds: 30)
    )
    scheduler.runScheduled()

    XCTAssertEqual(Self.sessionWriteTraces(in: lines).count, baselineWriteCount + 1)
  }

  func testReplaceExitedTerminalWritesDurableSessionOnceAfterShellExit() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try Self.runtime(adapter: adapter, lineSink: lines.enqueue)

    runtime.terminalProcessDidExit(
      "pane-1",
      report: .ghosttyChildExited(code: 5, runtimeMilliseconds: 35)
    )

    XCTAssertEqual(Self.sessionWriteTraces(in: lines).count, 1)
    let rows = try SessionStore(database: runtime.database).currentSessionRows()
    XCTAssertEqual(rows.paneTabs.map(\.id), ["pane-2"])
    XCTAssertFalse(Self.sessionPayload(rows).contains("exit_code"))
    XCTAssertFalse(Self.sessionPayload(rows).contains("runtimeMilliseconds"))
  }

  func testAdapterProcessExitCallbackRoutesThroughShellExitPolicy() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)

    adapter.emitProcessExit("pane-1", status: .exited(code: 0))

    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
  }

  func testCloseWorkspaceTabPolicyPreservesLastWorkspaceTabWithFreshTerminalAndTrace() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try Self.runtime(
      adapter: adapter,
      lastPaneExitPolicy: .closeWorkspaceTab,
      lineSink: lines.enqueue
    )

    runtime.terminalProcessDidExit("pane-1", status: .exited(code: 0))

    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-2"])
    let preservedTrace = try Self.traceAttributes(
      from: lines.lines,
      named: "last_workspace_tab_preserved"
    )
    XCTAssertEqual(preservedTrace["requested_cwd"] as? String, "/tmp/ibudo-close-policy")
    XCTAssertEqual(preservedTrace["effective_cwd"] as? String, "/tmp/ibudo-close-policy")
    XCTAssertEqual(preservedTrace["exit_status_source"] as? String, "runtime.status_only")
    XCTAssertEqual(preservedTrace["exit_code"] as? Int, 0)

    let event = try Self.terminalEvent(
      "terminal.process_exit.preserved_last_workspace_tab",
      in: runtime.activityEventStore
    )
    XCTAssertEqual(event.status, .blocked)
    XCTAssertEqual(event.diagnosticCode, "last_workspace_tab_preserved")
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.context.paneID, "pane-1")
    XCTAssertEqual(event.context.scopeType, .tab)
    XCTAssertEqual(event.context.scopeID, "tab-1")
  }

  func testProcessExitFromHiddenWorkspaceClosesOwningTabAndPreservesSelectedWorkspace() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter, lastPaneExitPolicy: .closeWorkspaceTab)
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = hiddenStore.createTab()
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore
    let selectedSurface = try Self.selectedSurface(runtime)

    runtime.terminalProcessDidExit("pane-1", status: .exited(code: 0))

    XCTAssertEqual(hiddenStore.tabs.map(\.id), ["tab-2"])
    XCTAssertEqual(hiddenStore.selectedTabID, "tab-2")
    XCTAssertEqual(selectedStore.tabs.map(\.id), ["tab-3"])
    XCTAssertEqual(runtime.selectedWorkspaceTabStore.tabs.map(\.id), ["tab-3"])
    XCTAssertTrue(
      runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for: "tab-3") === selectedSurface)
    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
  }

  func testProcessExitFromHiddenWorkspacePreparesReplacementWhenWorkspaceIsSelected() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter, lastPaneExitPolicy: .newTerminal)
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = runtime.createWorkspace(name: "Feature")
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])

    runtime.terminalProcessDidExit("pane-1", status: .exited(code: 0))

    XCTAssertEqual(hiddenStore.selectedTab?.paneContents.map(\.id), ["pane-3"])
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertNil(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-3"))

    XCTAssertEqual(runtime.selectWorkspace(WorkspaceStore.defaultWorkspaceID), .selected("base"))

    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2", "pane-3"])
    XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "pane-3")?.state, .running)
  }

  func testMissingOwnerProcessExitRecordsRegistryExitWithoutCrashing() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try Self.runtime(adapter: adapter, lineSink: lines.enqueue)

    runtime.terminalProcessDidExit("missing-pane", status: .exited(code: 0))

    XCTAssertNil(runtime.terminalRuntimeRegistry.debugSnapshot(for: "missing-pane"))
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-1"])
    XCTAssertTrue(lines.lines.contains { $0.contains("terminal.lifecycle.process_exit_stale") })
  }

  private static func runtime(
    adapter: RecordingClosePolicyTerminalRuntimeAdapter,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .newTerminal,
    lineSink: @escaping @Sendable (String) -> Void = { _ in },
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver? = nil,
    sessionPersistenceScheduler: SessionPersistenceScheduling =
      SessionPersistenceDispatchScheduler()
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: configuration(lastPaneExitPolicy: lastPaneExitPolicy),
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lineSink),
      copyToPasteboard: { _ in },
      workspaceTabMutationObserver: workspaceTabMutationObserver,
      sessionPersistenceScheduler: sessionPersistenceScheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-close-policy",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
  }

  private static func selectedSurface(_ runtime: IbudoRuntime) throws -> BonsplitWorkspaceTabSurface
  {
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap,
      dispatchAction: { request, confirmation in
        runtime.actionDispatcher.dispatch(
          request,
          context: runtime.currentActionContext(focusedWindowID: "window-1"),
          confirmation: confirmation
        )
      }
    )
    return try XCTUnwrap(projection.selectedBonsplitSurface())
  }

  private static func selectedSurfaceWithSessionCallbacks(_ runtime: IbudoRuntime) throws
    -> BonsplitWorkspaceTabSurface
  {
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap,
      onSessionLayoutChanged: {
        runtime.sessionPersistenceCoordinator?.recordObservedLayoutMutation(
          reason: "pane.layout.geometry")
      },
      onSessionFocusChanged: {
        runtime.sessionPersistenceCoordinator?.recordObservedFocusMutation(reason: "pane.focus")
      },
      dispatchAction: { request, confirmation in
        runtime.actionDispatcher.dispatch(
          request,
          context: runtime.currentActionContext(focusedWindowID: "window-1"),
          confirmation: confirmation
        )
      }
    )
    return try XCTUnwrap(projection.selectedBonsplitSurface())
  }

  private static func surfacePaneContentIDs(
    _ surface: BonsplitWorkspaceTabSurface
  ) -> [PaneContentID] {
    surface.controller.allTabIds.compactMap { tabID in
      surface.placeholderItem(for: tabID)?.id
    }
  }

  private static func assertRenderable(
    _ paneContentID: PaneContentID,
    in surface: BonsplitWorkspaceTabSurface,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let tabID = try XCTUnwrap(surface.tabID(for: paneContentID), file: file, line: line)
    let paneID = try XCTUnwrap(surface.paneID(for: paneContentID), file: file, line: line)
    let request = try XCTUnwrap(
      surface.renderRequest(for: tabID, in: paneID),
      file: file,
      line: line
    )
    XCTAssertEqual(request.paneContentID, paneContentID, file: file, line: line)
  }

  private static func flushMainQueue() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async {
        continuation.resume()
      }
    }
  }

  private static func terminalEvent(
    _ eventType: String,
    in store: ActivityEventStore,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> ActivityEventDraft {
    try activityEvent(eventType, category: .terminal, in: store, file: file, line: line)
  }

  private static func activityEvent(
    _ eventType: String,
    category: ActivityEventCategory,
    in store: ActivityEventStore,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> ActivityEventDraft {
    let events = try store.recent(
      limit: 20,
      filter: ActivityEventFilter(category: category)
    ).map(\.draft)
    return try XCTUnwrap(
      events.first { $0.eventType == eventType },
      file: file,
      line: line
    )
  }

  private static func sessionWriteTraces(in lines: InMemoryTraceLineSink) -> [String] {
    lines.lines.filter { $0.contains("storage.session.write") && $0.contains(#""written""#) }
  }

  private static func sessionPayload(_ rows: SessionRowSnapshot) -> String {
    (rows.windows.map(\.payload)
      + rows.workspaceTabs.map(\.payload)
      + rows.paneTabs.map(\.payload)
      + rows.layoutSnapshots.map(\.payload)).joined(separator: "\n")
  }

  private static func assertProcessExitMetadataForOutcome(
    _ eventType: String,
    report: TerminalProcessExitReport,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .newTerminal,
    paneContentID: PaneContentID = "pane-1",
    trigger: (IbudoRuntime, URL) throws -> Void,
    assertReportMetadata: (ActivityEventDraft) -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter, lastPaneExitPolicy: lastPaneExitPolicy)
    let reportedCWD = try Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: reportedCWD) }

    adapter.emitMetadata(paneContentID, .workingDirectory(reportedCWD.path))
    try trigger(runtime, reportedCWD)

    let event = try Self.terminalEvent(
      eventType, in: runtime.activityEventStore, file: file, line: line)
    XCTAssertEqual(event.context.cwd, reportedCWD.path, file: file, line: line)
    XCTAssertEqual(
      event.metadata["requested_cwd"],
      .string("/tmp/ibudo-close-policy"),
      file: file,
      line: line
    )
    XCTAssertEqual(
      event.metadata["reported_cwd"], .string(reportedCWD.path), file: file, line: line)
    XCTAssertEqual(
      event.metadata["effective_cwd"], .string(reportedCWD.path), file: file, line: line)
    XCTAssertEqual(
      event.metadata["exit_status_source"],
      .string(report.source.rawValue),
      file: file,
      line: line
    )
    assertReportMetadata(event)
  }

  private static func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-close-policy-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private static func traceAttributes(
    from lines: [String],
    named name: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> [String: Any] {
    let traceLine = try XCTUnwrap(
      lines.first { $0.contains("\"name\":\"\(name)\"") },
      file: file,
      line: line
    )
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(traceLine.utf8)) as? [String: Any],
      file: file,
      line: line
    )
    return try XCTUnwrap(object["attributes"] as? [String: Any], file: file, line: line)
  }

  private static func closePaneOneRequest() -> ActionRequest {
    ActionRequest(
      id: "pane.close",
      payload: [
        "workspace_tab_id": .string("tab-1"),
        "pane_id": .string("pane-1"),
      ]
    )
  }

  private static func replacePaneWithSSHTerminal(
    _ paneID: PaneContentID,
    in runtime: IbudoRuntime
  ) throws {
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
      fallbackTitle: "ssh prod"
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tab.id),
      .replaced(oldPaneContentID: paneID, newPaneContentID: paneID)
    )
    runtime.terminalRuntimeBootstrap.prepare(sshPane, in: tab.id)
  }

  private static func prompt(id: ActionConfirmationID) -> ActionConfirmationPrompt {
    ActionConfirmationPrompt(
      id: id,
      title: "Close Terminal?",
      message: "The terminal is still running.",
      destructive: true
    )
  }

  private static func configuration(
    lastPaneExitPolicy: TerminalLastPaneExitPolicy
  ) -> ConfigurationBootstrapResult {
    var config = IbudoConfig.defaults
    config.terminal.whenLastPaneExits = lastPaneExitPolicy
    return ConfigurationBootstrapResult(
      config: config,
      keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/ibudo-close-policy-config/config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/ibudo-close-policy-config/keymap.toml")
      ),
      createdFiles: [],
      configState: .loaded,
      keymapState: .loaded,
      diagnostics: []
    )
  }
}

@MainActor
private final class RecordingClosePolicyTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalProcessExitReportingAdapter, TerminalMetadataReportingAdapter,
  SSHTerminalRuntimeAdapter
{
  private var hosts: [PaneContentID: NSView] = [:]
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
  var metadataHandler: TerminalMetadataHandler?
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  private(set) var closeRequests: [(paneContentID: PaneContentID, reason: TerminalCloseReason)] = []
  private(set) var focusedPaneContentIDs: [PaneContentID] = []
  private(set) var blurredPaneContentIDs: [PaneContentID] = []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  var onDestroy: ((PaneContentID) -> Void)?

  func emitProcessExit(_ paneContentID: PaneContentID, status: TerminalProcessExitStatus) {
    processExitHandler?(paneContentID, .statusOnly(status))
  }

  func emitProcessExit(_ paneContentID: PaneContentID, report: TerminalProcessExitReport) {
    processExitHandler?(paneContentID, report)
  }

  func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    metadataHandler?(paneContentID, signal)
  }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    return .running(request.paneContentID)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareRequests.append(request)
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] {
      return host
    }
    let host = NSView()
    hosts[paneContentID] = host
    return host
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneContentIDs.append(paneContentID)
  }

  func blur(_ paneContentID: PaneContentID) {
    blurredPaneContentIDs.append(paneContentID)
  }

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeRequests.append((paneContentID, reason))
    if case .userConfirmed = reason {
      return .closed(paneContentID)
    }
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    onDestroy?(paneContentID)
    destroyedPaneContentIDs.append(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    nil
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}

@MainActor
private final class ClosePolicySessionPersistenceScheduler: SessionPersistenceScheduling {
  private var scheduled: [@MainActor () -> Void] = []

  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void)
    -> SessionPersistenceScheduledWork
  {
    let index = scheduled.count
    scheduled.append(operation)
    return ClosePolicySessionPersistenceScheduledWork { [weak self] in
      self?.scheduled[index] = {}
    }
  }

  func runScheduled() {
    let operations = scheduled
    scheduled.removeAll()
    operations.forEach { $0() }
  }
}

@MainActor
private final class ClosePolicySessionPersistenceScheduledWork: SessionPersistenceScheduledWork {
  private let cancelOperation: () -> Void

  init(cancel: @escaping () -> Void) {
    cancelOperation = cancel
  }

  func cancel() {
    cancelOperation()
  }
}
