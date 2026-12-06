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
  func testWorkspaceTabSelectClaimsSelectedNonTerminalPaneFocus() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    let firstTabID = store.selectedTabID
    let browserPaneID: PaneContentID
    switch store.createBrowserPane(context: BrowserPaneContext()) {
    case .created(let paneID):
      browserPaneID = paneID
    default:
      return XCTFail("Expected browser pane creation")
    }
    _ = store.createTab()
    var focusedPaneIDs: [PaneContentID] = []
    let handlers = WorkspaceTabActionHandlers.storeBacked(
      storeProvider: { store },
      focusPaneKeyboardOwner: { _, paneID, _ in
        focusedPaneIDs.append(paneID)
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )

    let result = handlers.select(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string(firstTabID.rawValue)]
      ),
      ActionContextSnapshot(),
      .none
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select")))
    XCTAssertEqual(focusedPaneIDs, [browserPaneID])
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

  func testWorkspaceNavigationUsesCapturedContextAndRejectsExplicitPayloadOverride() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.workspaceStore.createWorkspace(name: "One")
    _ = runtime.workspaceStore.createWorkspace(name: "Two")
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

  func testWorkspaceSelectionChangesFocusToTheSelectedPane() async throws {
    let runtime = try Self.runtime()
    let baseWorkspaceID = runtime.workspaceStore.selectedWorkspaceID
    let baseStore = runtime.selectedWorkspaceTabStore
    _ = baseStore.createTab()
    let basePaneID = try XCTUnwrap(baseStore.selectedTab?.focusState.selectedPaneContentID)

    func dispatch(_ id: ActionID, payload: [String: ActionPayload] = [:]) async throws {
      let result = try await runtime.dispatchThroughServer(
        ActionRequest(id: id, payload: payload),
        context: runtime.currentActionContext(focusedWindowID: "main-window")
      )
      assertSucceeded(result)
    }

    try await dispatch("workspace.create", payload: ["name": .string("Feature")])
    let featureWorkspaceID = runtime.workspaceStore.selectedWorkspaceID
    let featurePaneID = try XCTUnwrap(
      runtime.selectedWorkspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, featurePaneID)

    try await dispatch("workspace.select", payload: ["workspace_id": .string(baseWorkspaceID.rawValue)])
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, basePaneID)
    try await dispatch("workspace.next")
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, featurePaneID)
    try await dispatch("workspace.previous")
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, basePaneID)

    try await dispatch("workspace.next")
    try await dispatch("workspace.delete", payload: ["workspace_id": .string(featureWorkspaceID.rawValue)])
    XCTAssertEqual(runtime.terminalRuntimeRegistry.focusedPaneID, basePaneID)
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

    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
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
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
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

  func testWorkspaceTabNextDispatchEmitsNavigationSpan() async throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = try await runtime.dispatchThroughServer(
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

  func testWorkspaceTabNextAndPreviousWrapAtBoundaries() async throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = try await runtime.dispatchThroughServer(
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

  func testWorkspaceTabGotoSelectsExactExistingIndex() async throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = try await runtime.dispatchThroughServer(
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

  func testWorkspaceTabGotoZeroSelectsLastTab() async throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = try await runtime.dispatchThroughServer(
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
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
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

  func testWorkspaceTabGotoRejectsOutOfRangeAndNonFiniteIndices() throws {
    for index in [10.0, .infinity] {
      let database = try Self.migratedDatabase()
      let runtime = try RuntimeLaunchBootstrap.runtime(
        configuration: nil,
        database: database,
        runtimeTraceRecorder: Self.testTraceRecorder(),
        copyToPasteboard: { _ in },
        workspaceTabIDGenerator: .deterministic(prefix: "tab")
      )

      let availability = runtime.actionDispatcher.availability(
        ActionRequest(id: "workspace_tab.goto", payload: ["index": .number(index)]),
        context: runtime.currentActionContext(focusedWindowID: "window-1")
      )

      XCTAssertEqual(
        availability,
        .unavailable(
          ActionUnavailable(
            reason: "Workspace tab index is invalid.",
            diagnosticCode: "invalid_workspace_tab_index"
          )),
        "Requested index: \(index)"
      )
    }
  }

  func testWorkspaceTabGotoEmitsNavigationSpanWithRequestedIndex() async throws {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = try await runtime.dispatchThroughServer(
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

  func testWorkspaceTabPreviousUsesContextTabWhenStoreSelectionIsStale() async throws {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    _ = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = try await runtime.dispatchThroughServer(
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

}
