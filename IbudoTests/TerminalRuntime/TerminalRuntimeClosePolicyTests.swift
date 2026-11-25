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

  func testAcceptedSSHCloseMutatesLayoutThenCancelsBeforeTermination() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let surface = try Self.selectedSurface(runtime)
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    runtime.terminalRuntimeRegistry.destroy("pane-1")
    try Self.replacePaneWithSSHTerminal("pane-1", in: runtime)
    var acceptedOrder: [String] = []
    runtime.terminalRuntimeRegistry.bindSSHProcessTransitionHandler { _, snapshot in
      if snapshot.state == .cancelled {
        acceptedOrder.append("cancelled")
      }
    }
    adapter.onTerminate = { paneID in
      XCTAssertFalse(
        runtime.workspaceTabStore.selectedTab?.paneContents.contains(where: { $0.id == paneID })
          ?? true
      )
      acceptedOrder.append("terminated")
    }

    let result = runtime.actionDispatcher.dispatch(
      Self.closePaneOneRequest(),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertEqual(acceptedOrder, ["cancelled", "terminated"])
    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: "pane-1")?.state,
      .cancelled
    )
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

  static func runtime(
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

  static func selectedSurface(_ runtime: IbudoRuntime) throws -> BonsplitWorkspaceTabSurface {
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

  static func selectedSurfaceWithSessionCallbacks(_ runtime: IbudoRuntime) throws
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

  static func surfacePaneContentIDs(
    _ surface: BonsplitWorkspaceTabSurface
  ) -> [PaneContentID] {
    surface.controller.allTabIds.compactMap { tabID in
      surface.placeholderItem(for: tabID)?.id
    }
  }

  static func assertRenderable(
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

  static func flushMainQueue() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async {
        continuation.resume()
      }
    }
  }

  static func terminalEvent(
    _ eventType: String,
    in store: any ActivityEventSink,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> ActivityEventDraft {
    try activityEvent(eventType, category: .terminal, in: store, file: file, line: line)
  }

  static func activityEvent(
    _ eventType: String,
    category: ActivityEventCategory,
    in store: any ActivityEventSink,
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

  static func sessionPayload(_ rows: SessionRowSnapshot) -> String {
    (rows.windows.map(\.payload)
      + rows.workspaceTabs.map(\.payload)
      + rows.paneTabs.map(\.payload)
      + rows.layoutSnapshots.map(\.payload)).joined(separator: "\n")
  }

  static func assertProcessExitMetadataForOutcome(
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

  static func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-close-policy-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  static func traceAttributes(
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

  static func replacePaneWithSSHTerminal(
    _ paneID: PaneContentID,
    in runtime: IbudoRuntime
  ) throws {
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
      fallbackTitle: "ssh prod"
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tab.id),
      .replaced(oldPaneContentID: paneID, newPaneContentID: paneID)
    )
    runtime.terminalRuntimeBootstrap.prepare(sshPane, in: tab.id)
  }

  static func prompt(id: ActionConfirmationID) -> ActionConfirmationPrompt {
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
final class RecordingClosePolicyTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalProcessExitReportingAdapter, TerminalMetadataReportingAdapter,
  SSHTerminalRuntimeAdapter, TerminalClosePreflightingAdapter,
  TerminalChildTerminatingAdapter, SSHProcessEvidenceReportingAdapter
{
  private var hosts: [PaneContentID: NSView] = [:]
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
  var metadataHandler: TerminalMetadataHandler?
  var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  private(set) var closeRequests: [(paneContentID: PaneContentID, reason: TerminalCloseReason)] = []
  private(set) var focusedPaneContentIDs: [PaneContentID] = []
  private(set) var blurredPaneContentIDs: [PaneContentID] = []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  var onDestroy: ((PaneContentID) -> Void)?
  var onTerminate: ((PaneContentID) -> Void)?

  func emitProcessExit(_ paneContentID: PaneContentID, status: TerminalProcessExitStatus) {
    processExitHandler?(paneContentID, .statusOnly(status))
  }

  func emitProcessExit(_ paneContentID: PaneContentID, report: TerminalProcessExitReport) {
    processExitHandler?(paneContentID, report)
  }

  func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    metadataHandler?(paneContentID, signal)
  }

  func emitSSHExecSucceeded(_ paneContentID: PaneContentID) {
    guard
      let generation = sshPrepareRequests.first(where: { $0.paneContentID == paneContentID })?
        .generation
    else {
      return
    }
    sshProcessEvidenceHandler?(paneContentID, generation, .execSucceeded)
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

  func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeRequests.append((paneContentID, reason))
    if case .userConfirmed = reason {
      return .closed(paneContentID)
    }
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func terminateChild(_ paneContentID: PaneContentID) {
    onTerminate?(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    onDestroy?(paneContentID)
    destroyedPaneContentIDs.append(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    nil
  }
}
