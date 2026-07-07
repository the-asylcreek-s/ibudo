import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testRuntimeRetainsWorkspaceTabStoreAndDispatchesWorkspaceTabActions() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.workspaceTabStore.actionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(runtime.workspaceTabStore.tabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
  }

  func testWorkspaceTabCreateClaimsNewTerminalKeyboardOwner() throws {
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      "pane-2"
    )
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, "pane-2")

    let applied = try Self.parseTraceObject(
      from: lines.lines,
      named: "focus.transition.restore_applied"
    )
    let attributes = try XCTUnwrap(applied["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["focus.owner.restored"] as? String, "terminal")
    XCTAssertEqual(attributes["pane.focused.id"] as? String, "pane-2")
  }

  func testWorkspaceTabCreateFromNativeInputContextClaimsNewTerminalKeyboardOwner() throws {
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    var nativeInputContext = runtime.currentActionContext(focusedWindowID: "window-1")
    nativeInputContext.keyboardOwnerPane = nil

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: nativeInputContext
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").keyboardOwnerPane?.id,
      "pane-2"
    )
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, "pane-2")

    let applied = try Self.parseTraceObject(
      from: lines.lines,
      named: "focus.transition.restore_applied"
    )
    let attributes = try XCTUnwrap(applied["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["focus.owner.restored"] as? String, "terminal")
    XCTAssertEqual(attributes["pane.focused.id"] as? String, "pane-2")
  }

  func testCoordinatorPaneFocusReplaysTerminalFocusAfterEventSettles() async throws {
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let focusCountBefore = adapter.focusedPaneContentIDs.count

    let result = runtime.focusTransitionCoordinator.focusPane(
      "pane-1",
      context: context,
      reason: .paneFocusAction
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(Array(adapter.focusedPaneContentIDs.dropFirst(focusCountBefore)), ["pane-1"])

    try await Task.sleep(nanoseconds: 20_000_000)

    XCTAssertEqual(
      Array(adapter.focusedPaneContentIDs.dropFirst(focusCountBefore)),
      ["pane-1", "pane-1"]
    )
  }

  func testCoordinatorKeyboardOwnerReplaysWhenBonsplitSurfaceIsCreatedLater() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let placeholder = runtime.workspaceTabStore.reservePlaceholderPaneIdentity()
    _ = runtime.workspaceTabStore.applyBonsplitLayoutSnapshot(
      Self.twoPaneSnapshot(secondPaneID: placeholder.paneContent.id),
      appendingPaneContent: placeholder.paneContent
    )
    _ = runtime.workspaceTabStore.focusPaneContent("pane-2", in: "tab-1")
    let context = try XCTUnwrap(runtime.actionContext(tabID: "tab-1"))

    let result = runtime.focusTransitionCoordinator.focusPane(
      "pane-2",
      context: context,
      reason: .commandPaletteClosed
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertNil(runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for: "tab-1"))

    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneKeyboardOwner: runtime.paneKeyboardOwner(in:)
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let bonsplitPaneID = try XCTUnwrap(surface.paneID(for: "pane-2"))

    XCTAssertEqual(surface.controller.keyboardFocusedPaneId, bonsplitPaneID)
  }

  func testRuntimeWorkspaceAccessFollowsSelectedWorkspaceAndResolvesOwners() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let baseStore = runtime.selectedWorkspaceTabStore
    baseStore.showSidebarMode(PanelModeID.git, for: baseStore.selectedTabID)

    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let featureStore = runtime.selectedWorkspaceTabStore
    featureStore.showSidebarMode(PanelModeID.ports, for: featureStore.selectedTabID)

    XCTAssertTrue(runtime.workspaceTabStore === featureStore)
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").workspaceTab?.id,
      "tab-2"
    )
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").activePanelMode,
      PanelModeID.ports
    )
    XCTAssertEqual(runtime.tabStore(containing: "tab-1")?.selectedTabID, "tab-1")
    XCTAssertTrue(runtime.tabStore(containing: "tab-1") === baseStore)

    let featurePaneID = try XCTUnwrap(featureStore.selectedTab?.paneContents.first?.id)
    let featureOwner = try XCTUnwrap(runtime.paneOwner(for: featurePaneID))
    XCTAssertEqual(featureOwner.workspaceID, "workspace-1")
    XCTAssertEqual(featureOwner.workspaceTabID, "tab-2")
    XCTAssertEqual(featureOwner.paneContentID, featurePaneID)
    XCTAssertTrue(featureOwner.tabStore === featureStore)

    _ = runtime.selectWorkspace(WorkspaceStore.defaultWorkspaceID)

    XCTAssertTrue(runtime.selectedWorkspaceTabStore === baseStore)
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").workspaceTab?.id,
      "tab-1"
    )
    XCTAssertEqual(
      runtime.currentActionContext(focusedWindowID: "window-1").activePanelMode,
      PanelModeID.git
    )
  }

  func testWorkspaceTabCreateMutatesSelectedWorkspaceOnly() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(hiddenStore.tabs.map(\.id), ["tab-1"])
    XCTAssertEqual(selectedStore.tabs.map(\.id), ["tab-2", "tab-3"])
    XCTAssertEqual(selectedStore.selectedTabID, "tab-3")
  }

  func testWorkspaceTabNavigationUsesSelectedWorkspaceOnly() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = hiddenStore.createTab()
    _ = hiddenStore.selectTab("tab-1")
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore
    _ = selectedStore.createTab()
    _ = selectedStore.selectTab("tab-3")

    let nextResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.next"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let gotoResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(1)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(nextResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.next")))
    XCTAssertEqual(gotoResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))
    XCTAssertEqual(hiddenStore.selectedTabID, "tab-1")
    XCTAssertEqual(selectedStore.selectedTabID, "tab-3")
  }

  func testWorkspaceTabCloseTreatsHiddenWorkspaceTabIDAsNotFound() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let hiddenStore = runtime.selectedWorkspaceTabStore
    _ = hiddenStore.createTab()
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.close",
        payload: ["workspace_tab_id": .string("tab-2")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab was not found.",
          diagnosticCode: "workspace_tab_not_found"
        ))
    )
    XCTAssertEqual(hiddenStore.tabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(selectedStore.tabs.map(\.id), ["tab-3"])
  }

  func testWorkspaceDeletionRejectsBaseBeforeCleanupStarts() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )

    let result: WorkspaceDeletionRuntimeResult =
      runtime.deleteWorkspace(WorkspaceStore.defaultWorkspaceID)

    XCTAssertEqual(
      result,
      .protectedDefault(WorkspaceStore.defaultWorkspaceID)
    )
    XCTAssertTrue(adapter.closeRequests.isEmpty)
    XCTAssertEqual(
      runtime.workspaceStore.workspaces.map { $0.id }, [WorkspaceStore.defaultWorkspaceID])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
  }

  func testWorkspaceDeletionBlockedByTerminalConfirmationDoesNotMutateWorkspaces() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let beforeIDs = runtime.workspaceStore.workspaces.map { $0.id }
    let beforeSelection = runtime.workspaceStore.selectedWorkspaceID
    let prompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)
    adapter.onClose = {
      XCTAssertEqual(runtime.workspaceStore.workspaces.map { $0.id }, beforeIDs)
      XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, beforeSelection)
    }

    let result: WorkspaceDeletionRuntimeResult = runtime.deleteWorkspace(workspaceID)

    XCTAssertEqual(result, .requiresConfirmation(prompt))
    XCTAssertEqual(adapter.closeRequests.map { $0.paneContentID }, [paneID])
    XCTAssertTrue(adapter.destroyedPaneContentIDs.isEmpty)
    XCTAssertEqual(runtime.workspaceStore.workspaces.map { $0.id }, beforeIDs)
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, beforeSelection)

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace.lifecycle.delete_blocked"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "failed")
    XCTAssertEqual(attributes["workspace.id"] as? String, "workspace-1")
    XCTAssertEqual(attributes["workspace.name"] as? String, "Feature")
    XCTAssertEqual(attributes["workspace.index"] as? Double, 2)
    XCTAssertEqual(attributes["workspace.selected_tab_id"] as? String, "tab-2")
    XCTAssertEqual(
      attributes["diagnostic.code"] as? String,
      "terminal_close_requires_confirmation"
    )
  }

  func testWorkspaceDeletionBlockedBySSHTerminalConfirmationDoesNotMutateWorkspaces() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let tab = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab)
    let paneID = try XCTUnwrap(tab.paneContents.first?.id)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
      fallbackTitle: "ssh prod"
    )
    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tab.id),
      .replaced(oldPaneContentID: paneID, newPaneContentID: paneID)
    )
    runtime.terminalRuntimeBootstrap.prepare(sshPane, in: tab.id)
    let beforeIDs = runtime.workspaceStore.workspaces.map(\.id)
    let beforeSelection = runtime.workspaceStore.selectedWorkspaceID
    let prompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)

    let result: WorkspaceDeletionRuntimeResult = runtime.deleteWorkspace(workspaceID)

    XCTAssertEqual(result, .requiresConfirmation(prompt))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [paneID])
    XCTAssertTrue(adapter.destroyedPaneContentIDs.isEmpty)
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), beforeIDs)
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, beforeSelection)
  }

  func testWorkspaceDeletionBlockedByTerminalCloseFailureEmitsTrace() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let failure = TerminalRuntimeFailure(code: .terminalHandleMismatch, paneContentID: paneID)
    adapter.closeResults[paneID] = .failed(failure)

    let result: WorkspaceDeletionRuntimeResult = runtime.deleteWorkspace(workspaceID)

    XCTAssertEqual(result, .failed(failure))
    XCTAssertEqual(adapter.closeRequests.map { $0.paneContentID }, [paneID])
    XCTAssertTrue(adapter.destroyedPaneContentIDs.isEmpty)
    XCTAssertEqual(runtime.workspaceStore.workspaces.map { $0.id }, ["base", "workspace-1"])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace.lifecycle.delete_blocked"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "failed")
    XCTAssertEqual(attributes["workspace.id"] as? String, "workspace-1")
    XCTAssertEqual(attributes["workspace.name"] as? String, "Feature")
    XCTAssertEqual(attributes["workspace.index"] as? Double, 2)
    XCTAssertEqual(attributes["workspace.selected_tab_id"] as? String, "tab-2")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "terminal_close_failed")
  }

  func testWorkspaceDeletionClosesDestroysOwnedTerminalsBeforeCommit() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let baseID = runtime.workspaceStore.selectedWorkspaceID
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let firstPaneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    _ = runtime.selectedWorkspaceTabStore.createTab()
    let secondPaneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let beforeIDs = runtime.workspaceStore.workspaces.map { $0.id }
    let beforeSelection = runtime.workspaceStore.selectedWorkspaceID
    adapter.onClose = {
      XCTAssertEqual(runtime.workspaceStore.workspaces.map { $0.id }, beforeIDs)
      XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, beforeSelection)
    }

    let result: WorkspaceDeletionRuntimeResult = runtime.deleteWorkspace(workspaceID)

    XCTAssertEqual(result, .deleted(workspaceID, selectedWorkspaceID: baseID))
    XCTAssertEqual(adapter.closeRequests.map { $0.paneContentID }, [firstPaneID, secondPaneID])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [firstPaneID, secondPaneID])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map { $0.id }, [baseID])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, baseID)
    XCTAssertNil(runtime.paneOwner(for: firstPaneID))
    XCTAssertNil(runtime.paneOwner(for: secondPaneID))
  }

  func testWorkspaceDeletionCleansUpNonTerminalPaneLifecycleAndDestroysTerminals() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let terminalPaneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let browserPaneID = PaneContentID("pane-browser")
    let browserPane = PaneContentRecord(
      id: browserPaneID,
      displayIndex: 2,
      kind: .browser,
      fallbackTitle: "Browser"
    )
    let applyResult = runtime.selectedWorkspaceTabStore.applyBonsplitLayoutSnapshot(
      Self.twoPaneSnapshot(firstPaneID: terminalPaneID, secondPaneID: browserPaneID),
      appendingPaneContent: browserPane
    )
    XCTAssertEqual(applyResult, .applied("tab-2"))

    let result = runtime.deleteWorkspace(workspaceID)

    XCTAssertEqual(result, .deleted(workspaceID, selectedWorkspaceID: "base"))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [terminalPaneID])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [terminalPaneID])
    XCTAssertNil(runtime.paneOwner(for: terminalPaneID))
    XCTAssertNil(runtime.paneOwner(for: browserPaneID))

    let closeKinds = try Self.parseTraceObjects(from: lines.lines, named: "pane.lifecycle.close")
      .compactMap { record -> String? in
        let attributes = record["attributes"] as? [String: Any]
        return attributes?["pane.kind"] as? String
      }
    XCTAssertEqual(closeKinds, ["terminal", "browser"])
  }

  func testSelectedWorkspaceDeletionRefreshesProjectionToFallbackWorkspace() throws {
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in WorkspaceDeletionTerminalAdapter() },
      workspaceProjectionInvalidationObserver: {
        projection?.refresh()
      },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let baseSurfaceBeforeCreate = try XCTUnwrap(projection?.selectedBonsplitSurface())
    _ = runtime.createWorkspace(name: "Feature")
    let featureSurface = try XCTUnwrap(projection?.selectedBonsplitSurface())

    XCTAssertEqual(projection?.model.selectedTabID, "tab-2")
    XCTAssertFalse(baseSurfaceBeforeCreate.controller.isInteractive)
    XCTAssertTrue(featureSurface.controller.isInteractive)

    let result: WorkspaceDeletionRuntimeResult = runtime.deleteWorkspace("workspace-1")

    XCTAssertEqual(result, .deleted("workspace-1", selectedWorkspaceID: "base"))
    XCTAssertEqual(projection?.model.selectedTabID, "tab-1")
    XCTAssertEqual(projection?.actionContext().workspaceTab?.id, "tab-1")
    XCTAssertFalse(featureSurface.controller.isInteractive)
    let fallbackSurface = try XCTUnwrap(projection?.selectedBonsplitSurface())
    XCTAssertEqual(fallbackSurface.workspaceTabID, "tab-1")
    XCTAssertEqual(runtime.selectedBonsplitSurface()?.workspaceTabID, "tab-1")
  }

  func testRuntimeCreateWorkspacePreparesSelectedDefaultTerminal() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )

    let result = runtime.createWorkspace(name: "Feature")

    XCTAssertEqual(result, .created("workspace-1"))
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.prepareRequests.last?.workspaceTabID, "tab-2")
  }

  func testRuntimeDispatchesWorkspaceActionsThroughActionDispatcher() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in WorkspaceDeletionTerminalAdapter() },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.create", payload: ["name": .string("Feature")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.create"))
    )
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("base")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.select"))
    )
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "base")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "workspace.rename",
          payload: ["workspace_id": .string("workspace-1"), "name": .string("Renamed")]
        ),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.rename"))
    )
    XCTAssertEqual(runtime.workspaceStore.workspaces[1].name, "Renamed")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.next"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.next"))
    )
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.previous"),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.previous"))
    )
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "base")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("workspace-1")]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.delete"))
    )
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base"])
  }

  func testRuntimeSessionPersistenceWritesSelectedNonBaseWorkspaceSnapshot() throws {
    let lines = InMemoryTraceLineSink()
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      sessionPersistenceScheduler: TestSessionPersistenceScheduler(),
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")

    runtime.sessionPersistenceCoordinator?.writeNow(reason: "window.metadata")

    let rows = try SessionStore(database: database).currentSessionRows()
    XCTAssertEqual(rows.windows.map(\.selectedWorkspaceID), ["workspace-1"])
    XCTAssertEqual(rows.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(rows.workspaceTabs.map(\.workspaceID), ["base", "workspace-1"])
    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "storage.session.write"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["workspace_row_count"] as? Double, 2)
    XCTAssertEqual(attributes["selected_workspace_id"] as? String, "workspace-1")
    XCTAssertEqual(attributes["workspace_count"] as? Double, 2)
    XCTAssertEqual(attributes["workspace_tab_count"] as? Double, 2)
    XCTAssertEqual(attributes["pane_count"] as? Double, 2)
    XCTAssertEqual(attributes["layout_count"] as? Double, 2)
    XCTAssertEqual(attributes["warning_count"] as? Double, 0)
    XCTAssertFalse(lines.lines.contains { $0.contains("non_base_workspace_legacy_session_write") })
  }

  func testWorkspaceActionAvailabilityReflectsRuntimeState() throws {
    let bareDispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let missingRuntime = ActionUnavailable(
      reason: "Workspace runtime is not available for workspace.create.",
      diagnosticCode: "missing_workspace_runtime"
    )
    XCTAssertEqual(
      bareDispatcher.availability(
        ActionRequest(id: "workspace.create"), context: ActionContextSnapshot()),
      .unavailable(missingRuntime)
    )

    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )

    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.next"),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Only one workspace is available.",
          diagnosticCode: "single_workspace"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.previous"),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Only one workspace is available.",
          diagnosticCode: "single_workspace"
        ))
    )

    _ = runtime.createWorkspace(name: "Feature")
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.next"),
        context: runtime.currentActionContext()
      ),
      .available
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.previous"),
        context: runtime.currentActionContext()
      ),
      .available
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("missing")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace was not found.",
          diagnosticCode: "workspace_not_found"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(
          id: "workspace.rename",
          payload: ["workspace_id": .string("base"), "name": .string("Base")]
        ),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "The default workspace cannot be changed.",
          diagnosticCode: "protected_default_workspace"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("base")]),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "The default workspace cannot be changed.",
          diagnosticCode: "protected_default_workspace"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(
          id: "workspace.rename",
          payload: ["workspace_id": .string("workspace-1"), "name": .string("  ")]
        ),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace name cannot be empty.",
          diagnosticCode: "invalid_workspace_name"
        ))
    )
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("workspace-1")]),
        context: runtime.currentActionContext()
      ),
      .available
    )
  }

  func testWorkspaceCreateUsesGeneratedNamesForMissingEmptyAndWhitespaceNames() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )

    for request in [
      ActionRequest(id: "workspace.create"),
      ActionRequest(id: "workspace.create", payload: ["name": .string("")]),
      ActionRequest(id: "workspace.create", payload: ["name": .string("   ")]),
    ] {
      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(request, context: runtime.currentActionContext()),
        .succeeded(ActionDispatchReceipt(actionID: "workspace.create"))
      )
    }

    XCTAssertEqual(
      runtime.workspaceStore.workspaces.map(\.name),
      ["base", "Workspace 2", "Workspace 3", "Workspace 4"]
    )
  }

  func testWorkspaceDeleteDispatchConfirmationUsesTerminalPromptID() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let prompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)
    let request = ActionRequest(
      id: "workspace.delete",
      payload: ["workspace_id": .string("workspace-1")]
    )

    let firstResult = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext()
    )
    adapter.closeResults[paneID] = .closed(paneID)
    let retryResult = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext(),
      confirmation: .confirmed(prompt.id)
    )

    XCTAssertEqual(firstResult, .requiresConfirmation(prompt))
    XCTAssertEqual(retryResult, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason),
      [.userRequested, .userConfirmed(prompt.id)]
    )
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [paneID])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base"])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "base")
  }

  func testWorkspaceDeleteDispatchPromptsForMultipleTerminalsBeforeDeleting() throws {
    let adapter = ConfirmingWorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let firstPaneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    _ = runtime.selectedWorkspaceTabStore.createTab()
    let secondPaneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let firstPrompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(firstPaneID.rawValue)")
    let secondPrompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(secondPaneID.rawValue)")
    let request = ActionRequest(
      id: "workspace.delete",
      payload: ["workspace_id": .string("workspace-1")]
    )

    let firstResult = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext()
    )
    let secondResult = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext(),
      confirmation: .confirmed(firstPrompt.id)
    )
    let destroyedBeforeFinalConfirmation = adapter.destroyedPaneContentIDs
    let workspaceIDsBeforeFinalConfirmation = runtime.workspaceStore.workspaces.map(\.id)
    let selectedWorkspaceBeforeFinalConfirmation = runtime.workspaceStore.selectedWorkspaceID
    let finalResult = runtime.actionDispatcher.dispatch(
      request,
      context: runtime.currentActionContext(),
      confirmation: .confirmed(secondPrompt.id)
    )

    XCTAssertEqual(firstResult, .requiresConfirmation(firstPrompt))
    XCTAssertEqual(secondResult, .requiresConfirmation(secondPrompt))
    XCTAssertTrue(destroyedBeforeFinalConfirmation.isEmpty)
    XCTAssertEqual(workspaceIDsBeforeFinalConfirmation, ["base", "workspace-1"])
    XCTAssertEqual(selectedWorkspaceBeforeFinalConfirmation, "workspace-1")
    XCTAssertEqual(finalResult, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    XCTAssertEqual(
      adapter.closeRequests.map(\.paneContentID),
      [
        firstPaneID,
        secondPaneID,
        firstPaneID,
        secondPaneID,
      ]
    )
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason),
      [
        .userRequested,
        .userRequested,
        .userConfirmed(firstPrompt.id),
        .userConfirmed(secondPrompt.id),
      ]
    )
    XCTAssertEqual(adapter.cancelledPaneContentIDs, [])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [firstPaneID, secondPaneID])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base"])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "base")
  }

  func testWorkspaceDeletionDoesNotCloseConfirmedSSHPaneBeforeLaterConfirmation() throws {
    let adapter = WorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let workspaceID = runtime.workspaceStore.selectedWorkspaceID
    let firstPaneID = try prepareSelectedWorkspaceSSHTerminal(in: runtime, host: "first")
    _ = runtime.selectedWorkspaceTabStore.createTab()
    let secondPaneID = try prepareSelectedWorkspaceSSHTerminal(in: runtime, host: "second")
    let firstPrompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(firstPaneID.rawValue)")
    let secondPrompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(secondPaneID.rawValue)")
    adapter.closeResults[firstPaneID] = .requiresConfirmation(firstPrompt)
    adapter.closeResults[secondPaneID] = .requiresConfirmation(secondPrompt)

    let firstResult = runtime.deleteWorkspace(workspaceID)
    adapter.closeResults[firstPaneID] = .closed(firstPaneID)
    let secondResult = runtime.deleteWorkspace(
      workspaceID, confirmation: .confirmed(firstPrompt.id))

    XCTAssertEqual(firstResult, .requiresConfirmation(firstPrompt))
    XCTAssertEqual(secondResult, .requiresConfirmation(secondPrompt))
    XCTAssertEqual(adapter.closeRequests.map(\.paneContentID), [firstPaneID, secondPaneID])
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason),
      [.userRequested, .userRequested]
    )
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base", "workspace-1"])
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")
  }

  func testWorkspaceNavigationUsesCapturedContextAndRejectsExplicitPayloadOverride() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "One")
    _ = runtime.createWorkspace(name: "Two")
    let capturedBase = ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "base", index: 1, name: "base")
    )
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-2")

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.next"),
        context: capturedBase
      ),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.next"))
    )
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")

    let payloadOverrideResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace.previous",
        payload: ["workspace_id": .string("workspace-2")]
      ),
      context: capturedBase
    )
    guard case .failed(let failure) = payloadOverrideResult else {
      XCTFail("Expected invalid payload failure")
      return
    }
    XCTAssertEqual(failure.diagnostic.actionID, "workspace.previous")
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "invalid_payload")
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, "workspace-1")
  }

  func testWorkspaceNavigationRejectsStaleCapturedContextAndSingleWorkspace() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let singleSelection = runtime.workspaceStore.selectedWorkspaceID

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.next"),
        context: runtime.currentActionContext()
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Only one workspace is available.",
          diagnosticCode: "single_workspace"
        ))
    )
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, singleSelection)

    _ = runtime.createWorkspace(name: "Feature")
    let selectedBeforeStaleDispatch = runtime.workspaceStore.selectedWorkspaceID
    let staleContext = ActionContextSnapshot(
      workspace: WorkspaceActionContext(id: "missing", index: 9, name: "Missing")
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "workspace.previous"),
        context: staleContext
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Workspace was not found.",
          diagnosticCode: "workspace_not_found"
        ))
    )
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, selectedBeforeStaleDispatch)
  }

  func testWorkspaceSelectAlreadySelectedIsNonMutating() throws {
    var projection: WorkspaceTabActionContextProjection?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceProjectionInvalidationObserver: {
        projection?.refresh()
      },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      selectedWorkspaceContext: {
        runtime.workspaceStore.selectedWorkspaceActionContext()
      }
    )
    _ = runtime.createWorkspace(name: "Feature")
    let workspaceIDs = runtime.workspaceStore.workspaces.map(\.id)
    let selectedWorkspaceID = runtime.workspaceStore.selectedWorkspaceID
    let tabStripModel = projection?.model

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("workspace-1")]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace.select")))
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), workspaceIDs)
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, selectedWorkspaceID)
    XCTAssertEqual(projection?.model, tabStripModel)
  }

  func testWorkspaceTabNextDispatchEmitsNavigationSpan() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.next"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.next")))

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace_tab.operation.navigate"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["action.id"] as? String, "workspace_tab.next")
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-1")
  }

  func testWorkspaceTabNextAndPreviousWrapAtBoundaries() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let nextRequest = ActionRequest(id: "workspace_tab.next")
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let nextAvailability = runtime.actionDispatcher.availability(
      nextRequest,
      context: context
    )
    let nextResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.next"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let previousRequest = ActionRequest(id: "workspace_tab.previous")
    let previousAvailability = runtime.actionDispatcher.availability(
      previousRequest,
      context: context
    )
    let previousResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.previous"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(nextAvailability, .available)
    XCTAssertEqual(nextResult, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.next")))
    XCTAssertEqual(previousAvailability, .available)
    XCTAssertEqual(
      previousResult,
      .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.previous"))
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
  }

  func testWorkspaceTabGotoSelectsExactExistingIndex() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let request = ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)])
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let availability = runtime.actionDispatcher.availability(request, context: context)
    let result = runtime.actionDispatcher.dispatch(request, context: context)

    XCTAssertEqual(availability, .available)
    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-2")
  }

  func testWorkspaceTabGotoZeroSelectsLastTab() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-3")
  }

  func testWorkspaceTabGotoUsesContextWorkspaceWhenItIsNotSelected() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let baseStore = runtime.selectedWorkspaceTabStore
    _ = baseStore.createTab()
    _ = baseStore.selectTab("tab-1")
    _ = runtime.createWorkspace(name: "Feature")
    let selectedStore = runtime.selectedWorkspaceTabStore
    _ = selectedStore.createTab()
    _ = selectedStore.selectTab("tab-3")
    let baseContext = baseStore.actionContext(
      tabID: "tab-1",
      focusedWindowID: "window-1",
      workspace: WorkspaceActionContext(id: "base", index: 1, name: "base")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)]),
      context: baseContext
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))
    XCTAssertEqual(baseStore.selectedTabID, "tab-2")
    XCTAssertEqual(selectedStore.selectedTabID, "tab-3")
  }

  func testWorkspaceTabGotoRejectsMissingPositiveIndex() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let request = ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(2)])
    let expected = ActionUnavailable(
      reason: "Workspace tab index is not available.",
      diagnosticCode: "workspace_tab_index_not_found"
    )
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let availability = runtime.actionDispatcher.availability(request, context: context)
    let result = runtime.actionDispatcher.dispatch(request, context: context)

    XCTAssertEqual(availability, .unavailable(expected))
    XCTAssertEqual(result, .unavailable(expected))
  }

  func testWorkspaceTabGotoRejectsIndexAboveNine() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let availability = runtime.actionDispatcher.availability(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(10)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      availability,
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab index is invalid.",
          diagnosticCode: "invalid_workspace_tab_index"
        ))
    )
  }

  func testWorkspaceTabGotoRejectsNonFiniteIndex() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let availability = runtime.actionDispatcher.availability(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(.infinity)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(
      availability,
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab index is invalid.",
          diagnosticCode: "invalid_workspace_tab_index"
        ))
    )
  }

  func testWorkspaceTabGotoEmitsNavigationSpanWithRequestedIndex() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(0)]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.goto")))

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace_tab.operation.navigate"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(record["status"] as? String, "succeeded")
    XCTAssertEqual(attributes["action.id"] as? String, "workspace_tab.goto")
    XCTAssertEqual(attributes["workspace_tab.navigation"] as? String, "goto")
    XCTAssertEqual(attributes["workspace_tab.index"] as? Double, 0)
    XCTAssertEqual(attributes["workspace_tab.resolved_id"] as? String, "tab-2")
  }

  func testWorkspaceTabPreviousUsesContextTabWhenStoreSelectionIsStale() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    let firstTabContext = runtime.workspaceTabStore.actionContext(
      tabID: "tab-1",
      focusedWindowID: "window-1"
    )
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-3")

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.previous"),
      context: firstTabContext
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.previous")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTabID, "tab-3")
  }

  func testRuntimeKeepsWorkspaceTabLifecycleRecorderStronglyForTabMutations() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    _ = runtime.workspaceTabStore.createTab()

    let record = try Self.parseTraceObject(
      from: lines.lines,
      named: "workspace_tab.lifecycle.create"
    )
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["workspace_tab.id"] as? String, "tab-2")
  }

  func testRuntimeWorkspaceTabRecorderEmitsPaneLayoutSpans() throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let recorder = try XCTUnwrap(
      runtime.workspaceTabLifecycleRecorder as? PaneLayoutLifecycleRecording
    )

    recorder.recordSplitRight(
      tabID: "tab-1",
      sourceSlotID: "slot-1",
      createdSlotID: "slot-2",
      createdPaneContentID: "pane-2",
      splitID: "split-1"
    )
    recorder.recordReconcile(tabID: "tab-1", selectedSlotID: "slot-2", slotCount: 2)
    recorder.recordValidationFailed(
      tabID: "tab-1",
      selectedSlotID: "slot-2",
      slotCount: 2,
      reason: "invalid_layout"
    )

    let split = try Self.parseTraceObject(from: lines.lines, named: "pane_layout.split_right")
    let reconcile = try Self.parseTraceObject(from: lines.lines, named: "pane_layout.reconcile")
    let failure = try Self.parseTraceObject(
      from: lines.lines,
      named: "pane_layout.validation_failed"
    )

    XCTAssertEqual(split["status"] as? String, "succeeded")
    XCTAssertEqual(reconcile["status"] as? String, "succeeded")
    XCTAssertEqual(failure["status"] as? String, "failed")

    let splitAttributes = try XCTUnwrap(split["attributes"] as? [String: Any])
    XCTAssertEqual(splitAttributes["workspace_tab.id"] as? String, "tab-1")
    XCTAssertEqual(splitAttributes["pane_layout.source_slot_id"] as? String, "slot-1")
    XCTAssertEqual(splitAttributes["pane_layout.created_slot_id"] as? String, "slot-2")
    XCTAssertEqual(splitAttributes["pane_layout.created_pane_content_id"] as? String, "pane-2")
    XCTAssertEqual(splitAttributes["pane_layout.split_id"] as? String, "split-1")

    let reconcileAttributes = try XCTUnwrap(reconcile["attributes"] as? [String: Any])
    XCTAssertEqual(reconcileAttributes["pane_layout.selected_slot_id"] as? String, "slot-2")
    XCTAssertEqual(reconcileAttributes["pane_layout.slot_count"] as? Double, 2)

    let failureAttributes = try XCTUnwrap(failure["attributes"] as? [String: Any])
    XCTAssertEqual(failureAttributes["pane_layout.validation_reason"] as? String, "invalid_layout")
  }

  func testFailedWorkspaceTabDispatchActivityIncludesWorkspaceTabContext() throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )

    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(
        id: "workspace_tab.close",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1"),
      runtime: runtime.commandRoutingRuntime,
      source: "test",
      tracing: ActionDispatchTraceContext(
        runtimeTraceRecorder: Self.testTraceRecorder(),
        appendActivity: { result, request, context, traceContext in
          ActivityLaunchRecorder.record(
            result,
            request: request,
            context: context,
            store: runtime.activityEventStore,
            traceContext: traceContext
          )
        }
      )
    )

    let events = try runtime.activityEventStore.recent(limit: 10)
    guard
      let event = events.first(where: { draft in
        draft.draft.eventType == "command.dispatch.unavailable"
          && draft.draft.diagnosticCode == "last_workspace_tab"
      })?.draft
    else {
      return XCTFail("Expected unavailable workspace tab close event to be recorded")
    }

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last workspace tab.",
          diagnosticCode: "last_workspace_tab"
        )
      )
    )
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.context.scopeType, .tab)
    XCTAssertEqual(event.context.scopeID, "tab-1")
    XCTAssertNotNil(event.traceID)
    XCTAssertNotNil(event.spanID)
  }

  func testWorkspaceTabCreateUsesContextWorkspaceWhenItIsNotSelected() throws {
    let runtime = try Self.runtime()
    let selectedWorkspaceID = runtime.workspaceStore.selectedWorkspaceID
    guard
      case .created(let targetWorkspaceID) = runtime.workspaceStore.createWorkspace(name: "Feature")
    else {
      return XCTFail("Expected workspace creation to succeed")
    }
    let targetWorkspace = try XCTUnwrap(
      runtime.workspaceStore.workspaces.first { $0.id == targetWorkspaceID }
    )
    let targetTab = try XCTUnwrap(targetWorkspace.tabStore.selectedTab)
    let targetContext = ActionContextSnapshot(
      workspace: WorkspaceActionContext(
        id: targetWorkspace.id,
        index: targetWorkspace.displayIndex,
        name: targetWorkspace.name
      ),
      workspaceTab: WorkspaceTabContext(
        id: targetTab.id,
        index: targetTab.displayIndex,
        title: targetTab.actionContextTitle
      )
    )
    XCTAssertEqual(
      runtime.workspaceStore.selectWorkspace(selectedWorkspaceID),
      .selected(selectedWorkspaceID)
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: targetContext
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    let selectedWorkspace = try XCTUnwrap(
      runtime.workspaceStore.workspaces.first { $0.id == selectedWorkspaceID }
    )
    let updatedTargetWorkspace = try XCTUnwrap(
      runtime.workspaceStore.workspaces.first { $0.id == targetWorkspaceID }
    )
    XCTAssertEqual(selectedWorkspace.tabStore.tabs.count, 1)
    XCTAssertEqual(updatedTargetWorkspace.tabStore.tabs.count, 2)
  }
}

@MainActor
private func prepareSelectedWorkspaceTerminal(in runtime: IbudoRuntime) throws -> PaneContentID {
  let tab = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab)
  let pane = try XCTUnwrap(tab.paneContents.first)
  runtime.terminalRuntimeBootstrap.prepare(pane, in: tab.id)
  return pane.id
}

@MainActor
private func prepareSelectedWorkspaceSSHTerminal(
  in runtime: IbudoRuntime,
  host: String
) throws -> PaneContentID {
  let tab = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab)
  let pane = try XCTUnwrap(tab.paneContents.first)
  let sshPane = PaneContentRecord(
    id: pane.id,
    displayIndex: pane.displayIndex,
    kind: .sshTerminal,
    sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: host)),
    fallbackTitle: "ssh \(host)"
  )
  XCTAssertEqual(
    runtime.selectedWorkspaceTabStore.replacePaneContent(pane.id, with: sshPane, in: tab.id),
    .replaced(oldPaneContentID: pane.id, newPaneContentID: pane.id)
  )
  runtime.terminalRuntimeBootstrap.prepare(sshPane, in: tab.id)
  return pane.id
}

private func workspaceDeletionClosePrompt(id: ActionConfirmationID) -> ActionConfirmationPrompt {
  ActionConfirmationPrompt(
    id: id,
    title: "Close terminal?",
    message: "A terminal is still running.",
    destructive: true
  )
}

@MainActor
private final class WorkspaceDeletionTerminalAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter
{
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  var onClose: (() -> Void)?
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  private(set) var closeRequests: [(paneContentID: PaneContentID, reason: TerminalCloseReason)] =
    []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private var handles: Set<PaneContentID> = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareRequests.append(request)
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }
    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    onClose?()
    closeRequests.append((paneContentID, reason))
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    destroyedPaneContentIDs.append(paneContentID)
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }
}

@MainActor
private final class ConfirmingWorkspaceDeletionTerminalAdapter: TerminalRuntimeAdapter,
  TerminalCloseCancellationAdapter
{
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var closeRequests: [(paneContentID: PaneContentID, reason: TerminalCloseReason)] =
    []
  private(set) var cancelledPaneContentIDs: [PaneContentID] = []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private var handles: Set<PaneContentID> = []
  private var closingHandles: Set<PaneContentID> = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }
    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeRequests.append((paneContentID, reason))
    guard handles.contains(paneContentID) else {
      return .notRunning(paneContentID)
    }

    let prompt = workspaceDeletionClosePrompt(id: "workspace-delete-\(paneContentID.rawValue)")
    switch reason {
    case .userRequested:
      return .requiresConfirmation(prompt)
    case .userConfirmed(let confirmationID) where confirmationID == prompt.id:
      closingHandles.insert(paneContentID)
      return .closed(paneContentID)
    case .userConfirmed:
      return .requiresConfirmation(prompt)
    case .paneDestroyed, .runtimeFailed:
      closingHandles.insert(paneContentID)
      return .closed(paneContentID)
    }
  }

  func cancelClose(_ paneContentID: PaneContentID) {
    guard closingHandles.remove(paneContentID) != nil else {
      return
    }
    cancelledPaneContentIDs.append(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    destroyedPaneContentIDs.append(paneContentID)
    closingHandles.remove(paneContentID)
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }
}
