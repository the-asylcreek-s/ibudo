import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapTmuxTests {
  func testSSHPanesAreSkipped() async throws {
    let runner = RecordingTmuxCommandRunner()
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
      fallbackTitle: "ssh prod"
    )
    _ = runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tabID)

    await runtime.refreshFocusedTmuxTerminalContext(
      now: Date(timeIntervalSinceReferenceDate: 1_001))

    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status, .notApplicable)
    let commands = await runner.commandSnapshot()
    XCTAssertEqual(commands, [])
  }

  func testWorkspaceTabCloseRemovesTmuxStateForClosedTabPane() throws {
    let runtime = try RuntimeLaunchBootstrapTests.tmuxRuntime()
    let initialTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let createResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      createResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    let closingTab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let closingTabID = closingTab.id
    XCTAssertNotEqual(closingTabID, initialTabID)
    let terminalPaneIDs = closingTab.paneContents
      .filter(\.kind.isTerminalLike)
      .map(\.id)
    XCTAssertEqual(terminalPaneIDs.count, 1)

    for (offset, terminalPaneID) in terminalPaneIDs.enumerated() {
      XCTAssertTrue(
        runtime.recordTmuxIdentityHint(
          Self.identityHint(
            tabID: closingTabID,
            paneID: terminalPaneID,
            tmuxPaneID: "%\(offset + 3)",
            observedAt: Date(timeIntervalSinceReferenceDate: 1_000 + TimeInterval(offset))
          ),
          instanceID: "tmux-close-\(offset)"
        )
      )
      runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: terminalPaneID)
      XCTAssertNotNil(runtime.tmuxIdentityHint(for: terminalPaneID))
      XCTAssertEqual(
        runtime.terminalContextProviderSnapshot().tmuxProvider(for: terminalPaneID).status,
        .available
      )
    }

    let closeResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.close",
        payload: ["workspace_tab_id": .string(closingTabID.rawValue)]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(closeResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.close")))
    XCTAssertFalse(runtime.workspaceTabStore.tabs.contains { $0.id == closingTabID })
    for terminalPaneID in terminalPaneIDs {
      XCTAssertNil(runtime.tmuxIdentityHint(for: terminalPaneID))
      XCTAssertEqual(
        runtime.terminalContextProviderSnapshot().tmuxProvider(for: terminalPaneID).status,
        .notRegistered
      )
    }
  }

  func testFocusedPaneCloseWithoutPayloadRemovesTmuxStateForClosedPane() throws {
    let runtime = try RuntimeLaunchBootstrapTests.tmuxRuntime()
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let initialPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: initialPaneID), .succeeded)
    let focusedPaneID = try XCTUnwrap(runtime.currentActionContext().commandDeliveryTargetPane?.id)
    let survivorPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id != focusedPaneID }?.id
    )

    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: focusedPaneID,
          tmuxPaneID: "%3",
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
        ),
        instanceID: "tmux-focused-close"
      )
    )
    runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: focusedPaneID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: survivorPaneID,
          tmuxPaneID: "%4",
          observedAt: Date(timeIntervalSinceReferenceDate: 1_001)
        ),
        instanceID: "tmux-survivor"
      )
    )
    runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: survivorPaneID)

    let closeResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.close"),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(closeResult, .succeeded(ActionDispatchReceipt(actionID: "pane.close")))
    XCTAssertNil(runtime.tmuxIdentityHint(for: focusedPaneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: focusedPaneID).status,
      .notRegistered
    )
    XCTAssertNotNil(runtime.tmuxIdentityHint(for: survivorPaneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: survivorPaneID).status,
      .available
    )
  }

  func testProcessExitClosePaneRemovesTmuxStateForExitedPane() throws {
    let runtime = try RuntimeLaunchBootstrapTests.tmuxRuntime()
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let initialPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: initialPaneID), .succeeded)
    let exitedPaneID = try XCTUnwrap(runtime.currentActionContext().commandDeliveryTargetPane?.id)
    let survivorPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.id != exitedPaneID }?.id
    )
    Self.recordAvailableTmuxState(
      runtime,
      tabID: tabID,
      paneID: exitedPaneID,
      tmuxPaneID: "%3",
      instanceID: "tmux-exited-pane"
    )
    Self.recordAvailableTmuxState(
      runtime,
      tabID: tabID,
      paneID: survivorPaneID,
      tmuxPaneID: "%4",
      instanceID: "tmux-survivor-pane"
    )

    runtime.terminalProcessDidExit(exitedPaneID, status: .exited(code: 0))

    XCTAssertNil(runtime.tmuxIdentityHint(for: exitedPaneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: exitedPaneID).status,
      .notRegistered
    )
    XCTAssertNotNil(runtime.tmuxIdentityHint(for: survivorPaneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: survivorPaneID).status,
      .available
    )
  }

  func testProcessExitCloseTabRemovesTmuxStateForClosedTabPanes() throws {
    let runtime = try RuntimeLaunchBootstrapTests.runtime(lastPaneExitPolicy: .closeWorkspaceTab)
    let initialTabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let createResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext()
    )
    XCTAssertEqual(
      createResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    let closingTab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let closingTabID = closingTab.id
    XCTAssertNotEqual(closingTabID, initialTabID)
    let terminalPaneIDs = closingTab.paneContents
      .filter(\.kind.isTerminalLike)
      .map(\.id)
    XCTAssertEqual(terminalPaneIDs.count, 1)
    for (offset, terminalPaneID) in terminalPaneIDs.enumerated() {
      Self.recordAvailableTmuxState(
        runtime,
        tabID: closingTabID,
        paneID: terminalPaneID,
        tmuxPaneID: "%\(offset + 3)",
        instanceID: "tmux-process-exit-tab-\(offset)"
      )
    }

    runtime.terminalProcessDidExit(terminalPaneIDs[0], status: .exited(code: 0))

    XCTAssertFalse(runtime.workspaceTabStore.tabs.contains { $0.id == closingTabID })
    for terminalPaneID in terminalPaneIDs {
      XCTAssertNil(runtime.tmuxIdentityHint(for: terminalPaneID))
      XCTAssertEqual(
        runtime.terminalContextProviderSnapshot().tmuxProvider(for: terminalPaneID).status,
        .notRegistered
      )
    }
  }

  func testProcessExitReplaceTerminalRemovesTmuxStateForOldPane() throws {
    let runtime = try RuntimeLaunchBootstrapTests.tmuxRuntime()
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let exitedPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    Self.recordAvailableTmuxState(
      runtime,
      tabID: tabID,
      paneID: exitedPaneID,
      tmuxPaneID: "%3",
      instanceID: "tmux-replaced-pane"
    )

    runtime.terminalProcessDidExit(exitedPaneID, status: .exited(code: 0))

    let replacementPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertNotEqual(replacementPaneID, exitedPaneID)
    XCTAssertNil(runtime.tmuxIdentityHint(for: exitedPaneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: exitedPaneID).status,
      .notRegistered
    )
  }

  func testRuntimeRecordsAndRemovesTmuxIdentityHintsWithoutRecordingActivePaneCWD() throws {
    let runtime = try RuntimeLaunchBootstrapTests.tmuxRuntime()
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let observedAt = Date(timeIntervalSinceReferenceDate: 1_000)

    let hint = TmuxTerminalIdentityHint(
      workspaceTabID: tabID,
      paneContentID: paneID,
      socketPath: "/private/tmp/tmux-501/default",
      socketName: "default",
      tmuxPaneID: "%3",
      serverPID: 12345,
      focusedTerminalProofSource: "pane_tty",
      focusedTerminalProofValue: "/dev/ttys001",
      observedAt: observedAt
    )

    XCTAssertTrue(runtime.recordTmuxIdentityHint(hint, instanceID: "tmux-1"))
    XCTAssertEqual(runtime.tmuxIdentityHint(for: paneID), hint)
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status,
      .notRegistered
    )

    XCTAssertTrue(
      runtime.refreshTmuxIdentityHint(instanceID: "tmux-1", observedAt: observedAt, for: paneID))
    XCTAssertFalse(
      runtime.refreshTmuxIdentityHint(instanceID: "other-tmux", observedAt: observedAt, for: paneID)
    )
    XCTAssertTrue(runtime.unregisterTmuxIdentityHint(instanceID: "tmux-1", for: paneID))
    XCTAssertNil(runtime.tmuxIdentityHint(for: paneID))
  }

  private static func recordAvailableTmuxState(
    _ runtime: IbudoRuntime,
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    tmuxPaneID: String,
    instanceID: String
  ) {
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        Self.identityHint(
          tabID: tabID,
          paneID: paneID,
          tmuxPaneID: tmuxPaneID,
          observedAt: Date(timeIntervalSinceReferenceDate: 1_000)
        ),
        instanceID: instanceID
      )
    )
    runtime.recordTmuxTerminalContextProvider(Self.availableProvider(), for: paneID)
    XCTAssertNotNil(runtime.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status,
      .available
    )
  }
}

extension RuntimeLaunchBootstrapTests {
  fileprivate static func tmuxRuntime() throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: { _ in }
    )
  }

  fileprivate static func runtime(lastPaneExitPolicy: TerminalLastPaneExitPolicy) throws
    -> IbudoRuntime
  {
    var config = IbudoConfig.defaults
    config.terminal.whenLastPaneExits = lastPaneExitPolicy
    return try RuntimeLaunchBootstrap.runtime(
      configuration: ConfigurationBootstrapResult(
        config: config,
        keymap: .defaults,
        paths: ConfigurationPaths(
          configURL: URL(fileURLWithPath: "/tmp/ibudo-runtime-tmux-config/config.toml"),
          keymapURL: URL(fileURLWithPath: "/tmp/ibudo-runtime-tmux-config/keymap.toml")
        ),
        createdFiles: [],
        configState: .loaded,
        keymapState: .loaded,
        diagnostics: []
      ),
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: { _ in }
    )
  }
}
