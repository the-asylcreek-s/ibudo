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

  func testCoordinatorPaneFocusAttemptsTerminalFocusOnce() throws {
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

    XCTAssertEqual(
      Array(adapter.focusedPaneContentIDs.dropFirst(focusCountBefore)),
      ["pane-1"]
    )
  }

  func testCoordinatorKeyboardOwnerStaysPendingWhenBonsplitSurfaceIsCreatedLater() throws {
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
    XCTAssertNotNil(surface.paneID(for: "pane-2"))
    XCTAssertNil(surface.controller.keyboardFocusedPaneId)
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

}
