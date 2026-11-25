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
extension TerminalRuntimeClosePolicyTests {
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

  func testShellExitDoesNotBlindlyReplaySelectedTerminalFocusAfterCloseSettles() async throws {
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

    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-2", "pane-1"])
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
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
    XCTAssertEqual(Self.surfacePaneContentIDs(surface), ["23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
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
    XCTAssertEqual(event.metadata["replacement_pane_id"], .string("23F5F6EB-0EBD-5062-9F81-EF5279079E56"))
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

    XCTAssertEqual(Self.surfacePaneContentIDs(surface), ["23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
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
      XCTAssertEqual(Self.surfacePaneContentIDs(surface), ["23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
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
        sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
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
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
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
      sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
      fallbackTitle: "ssh prod"
    )
    runtime.terminalRuntimeRegistry.destroy(paneID)
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tab.id),
      .replaced(oldPaneContentID: paneID, newPaneContentID: paneID)
    )
    runtime.terminalRuntimeBootstrap.prepare(sshPane, in: tab.id)
    adapter.emitSSHExecSucceeded(paneID)

    runtime.terminalProcessDidExit(paneID, status: .exited(code: 0))

    XCTAssertEqual(
      runtime.terminalRuntimeRegistry.sshProcessSnapshot(for: paneID)?.state,
      .exited
    )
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
    XCTAssertEqual(rows.paneTabs.map(\.id), ["23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
    XCTAssertFalse(Self.sessionPayload(rows).contains("exit_code"))
    XCTAssertFalse(Self.sessionPayload(rows).contains("runtimeMilliseconds"))
  }

  func testAdapterProcessExitCallbackRoutesThroughShellExitPolicy() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)

    adapter.emitProcessExit("pane-1", status: .exited(code: 0))

    XCTAssertEqual(adapter.destroyedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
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
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.paneContents.map(\.id), ["23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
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

    XCTAssertEqual(hiddenStore.selectedTab?.paneContents.map(\.id), ["23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertNil(runtime.terminalRuntimeRegistry.debugSnapshot(for: "23F5F6EB-0EBD-5062-9F81-EF5279079E56"))

    XCTAssertEqual(runtime.selectWorkspace(WorkspaceStore.defaultWorkspaceID), .selected("base"))

    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2", "23F5F6EB-0EBD-5062-9F81-EF5279079E56"])
    XCTAssertEqual(runtime.terminalRuntimeRegistry.debugSnapshot(for: "23F5F6EB-0EBD-5062-9F81-EF5279079E56")?.state, .running)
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

  private static func sessionWriteTraces(in lines: InMemoryTraceLineSink) -> [String] {
    lines.lines.filter { $0.contains("storage.session.write") && $0.contains(#""written""#) }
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
