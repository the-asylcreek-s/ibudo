import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import Ibudo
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

  func testLastPaneCloseRejectionDoesNotTouchTerminalRuntime() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = try Self.selectedSurface(runtime)

    let result = PaneActionHandlers.dispatchClose(
      target: PaneActionTarget(tabID: "tab-1", paneID: "pane-1", paneIDWasRequested: true),
      store: runtime.workspaceTabStore,
      terminalRuntimeRegistry: runtime.terminalRuntimeRegistry,
      confirmation: .none,
      surfaceForTab: runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for:)
    )

    XCTAssertEqual(
      result,
      .unavailable(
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

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.focusedPaneContentID, "pane-3")
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, "pane-3")

    let survivingTabID = try XCTUnwrap(surface.tabID(for: "pane-3"))
    let survivingPaneID = try XCTUnwrap(surface.paneID(for: "pane-3"))
    let request = try XCTUnwrap(surface.renderRequest(for: survivingTabID, in: survivingPaneID))
    XCTAssertTrue(request.isFocused)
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

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.focusedPaneContentID, "pane-3")
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, "pane-3")

    let survivingTabID = try XCTUnwrap(surface.tabID(for: "pane-3"))
    let survivingPaneID = try XCTUnwrap(surface.paneID(for: "pane-3"))
    let request = try XCTUnwrap(surface.renderRequest(for: survivingTabID, in: survivingPaneID))
    XCTAssertTrue(request.isFocused)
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

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.focusedPaneContentID, "pane-2")
    XCTAssertEqual(adapter.focusedPaneContentIDs.last, "pane-2")

    let survivingTabID = try XCTUnwrap(surface.tabID(for: "pane-2"))
    let survivingPaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))
    let request = try XCTUnwrap(surface.renderRequest(for: survivingTabID, in: survivingPaneID))
    XCTAssertTrue(request.isFocused)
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

  func testShellExitIgnoresSSHTerminalPane() throws {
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
        fallbackTitle: "SSH"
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
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in })
    )

    router.handleExit(paneContentID: "pane-1", status: .exited(code: 0))

    XCTAssertEqual(adapter.prepareRequests, [])
    XCTAssertEqual(store.selectedTab?.paneContents.map(\.id), ["pane-1"])
    XCTAssertEqual(store.selectedTab?.paneContents.first?.kind, .sshTerminal)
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
    XCTAssertTrue(lines.lines.contains { $0.contains("\"name\":\"last_workspace_tab_preserved\"") })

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

  private static func runtime(
    adapter: RecordingClosePolicyTerminalRuntimeAdapter,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .newTerminal,
    lineSink: @escaping @Sendable (String) -> Void = { _ in },
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver? = nil
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: configuration(lastPaneExitPolicy: lastPaneExitPolicy),
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lineSink),
      copyToPasteboard: { _ in },
      workspaceTabMutationObserver: workspaceTabMutationObserver,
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
    let events = try store.recent(
      limit: 20,
      filter: ActivityEventFilter(category: .terminal)
    ).map(\.draft)
    return try XCTUnwrap(
      events.first { $0.eventType == eventType },
      file: file,
      line: line
    )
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
  TerminalProcessExitReportingAdapter
{
  private var hosts: [PaneContentID: NSView] = [:]
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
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

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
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
