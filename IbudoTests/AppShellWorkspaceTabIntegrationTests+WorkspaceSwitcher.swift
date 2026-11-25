import AppKit
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import SwiftUI
import XCTest

@testable import IbudoAppShell

#if !IBUDO_COMPONENT_TESTS
  @testable import IbudoDebug
#endif

@MainActor
extension AppShellWorkspaceTabIntegrationTests {
  func testWorkspaceSwitcherModelProjectionRendersWorkspaceOrderAndSelection() {
    let model = WorkspaceSwitcherModel(
      localWorkspaces: [
        .init(
          id: "base",
          name: "base",
          isDefault: true
        ),
        .init(
          id: "workspace-1",
          name: "Feature",
          isDefault: false
        ),
      ],
      selectedWorkspaceID: "workspace-1"
    )

    XCTAssertEqual(model.items.map(\.id.resourceID), ["base", "workspace-1"])
    XCTAssertEqual(model.selectedItem?.name, "Feature")
    XCTAssertEqual(model.closedButtonTitle, "2 Feature")
  }

  func testWorkspaceSwitcherRowsExposeDefaultAndNonDefaultControls() {
    let model = WorkspaceSwitcherModel(
      localWorkspaces: [
        .init(
          id: "base",
          name: "base",
          isDefault: true
        ),
        .init(
          id: "workspace-1",
          name: "Feature",
          isDefault: false
        ),
      ],
      selectedWorkspaceID: "base"
    )

    XCTAssertEqual(model.items[0].availableControls, [.select])
    XCTAssertEqual(model.items[1].availableControls, [.select, .rename, .delete])
  }

  func testWorkspaceSwitcherCreateAppearsAfterWorkspaceRows() {
    let model = WorkspaceSwitcherModel(
      localWorkspaces: [
        .init(
          id: "base",
          name: "base",
          isDefault: true
        )
      ],
      selectedWorkspaceID: "base"
    )

    XCTAssertEqual(
      model.menuEntries,
      [
        .workspace(localWorkspace("base")), .footerAction(.create(serverID: "local")),
        .footerAction(.addServer),
      ]
    )
  }

  func testWorkspaceSwitcherDispatchHelpersEmitExactActionRequests() {
    let model = WorkspaceSwitcherModel(
      localWorkspaces: [
        .init(
          id: "base",
          name: "base",
          isDefault: true
        ),
        .init(
          id: "workspace-1",
          name: "Feature",
          isDefault: false
        ),
      ],
      selectedWorkspaceID: "base"
    )
    let recorder = ActionRequestRecorder()

    let workspace = localWorkspace("workspace-1")
    let actions: [WorkspaceSwitcherAction] = [
      .create(serverID: "local"), .select(workspace), .rename(workspace, name: " Renamed "),
      .delete(workspace),
    ]
    for action in actions {
      _ = model.perform(action) { request, _ in recorder.record(request) }
    }

    XCTAssertEqual(
      recorder.requests,
      [
        ActionRequest(id: "workspace.create"),
        ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("workspace-1")]),
        ActionRequest(
          id: "workspace.rename",
          payload: ["workspace_id": .string("workspace-1"), "name": .string("Renamed")]
        ),
        ActionRequest(id: "workspace.delete", payload: ["workspace_id": .string("workspace-1")]),
      ]
    )
  }

  func testWorkspaceSwitcherRenameIgnoresEmptyTrimmedName() {
    let model = WorkspaceSwitcherModel(
      localWorkspaces: [
        .init(
          id: "workspace-1",
          name: "Feature",
          isDefault: false
        )
      ],
      selectedWorkspaceID: "workspace-1"
    )
    let recorder = ActionRequestRecorder()

    let result = model.perform(.rename(localWorkspace("workspace-1"), name: " \n ")) {
      request, _ in recorder.record(request)
    }

    guard case .unavailable = result else {
      return XCTFail("Expected blank name to be unavailable")
    }
    XCTAssertTrue(recorder.requests.isEmpty)
  }

  func testWorkspaceSwitcherLocalStateKeepsPopoverOpenWhenCreateFailsOrIsUnavailable() {
    let model = workspaceSwitcherModel()
    let failure = workspaceSwitcherFailure(actionID: "workspace.create")
    let unavailable = ActionUnavailable(
      reason: "Workspace runtime unavailable",
      diagnosticCode: "missing_workspace_runtime"
    )

    var failedState = WorkspaceSwitcherViewState(isPopoverPresented: true)
    failedState.finishCreate(.failed(failure))
    var unavailableState = WorkspaceSwitcherViewState(isPopoverPresented: true)
    unavailableState.finishCreate(.unavailable(unavailable))

    XCTAssertTrue(failedState.isPopoverPresented)
    XCTAssertTrue(unavailableState.isPopoverPresented)
    XCTAssertEqual(model, workspaceSwitcherModel())
  }

  func testWorkspaceSwitcherLocalStateKeepsPopoverOpenWhenSelectFailsOrIsUnavailable() {
    let model = workspaceSwitcherModel()
    let failure = workspaceSwitcherFailure(actionID: "workspace.select")
    let unavailable = ActionUnavailable(
      reason: "Workspace not found",
      diagnosticCode: "workspace_not_found"
    )

    var failedState = WorkspaceSwitcherViewState(isPopoverPresented: true)
    failedState.finishSelect(.failed(failure))
    var unavailableState = WorkspaceSwitcherViewState(isPopoverPresented: true)
    unavailableState.finishSelect(.unavailable(unavailable))

    XCTAssertTrue(failedState.isPopoverPresented)
    XCTAssertTrue(unavailableState.isPopoverPresented)
    XCTAssertEqual(model, workspaceSwitcherModel())
  }

  func testWorkspaceSwitcherLocalStateKeepsRenameSheetOpenWhenRenameFailsOrIsUnavailable() {
    let model = workspaceSwitcherModel()
    let failure = workspaceSwitcherFailure(actionID: "workspace.rename")
    let unavailable = ActionUnavailable(
      reason: "Workspace runtime unavailable",
      diagnosticCode: "missing_workspace_runtime"
    )

    var failedState = WorkspaceSwitcherViewState(
      isPopoverPresented: true,
      renamingWorkspaceID: localWorkspace("workspace-1")
    )
    failedState.finishRename(.failed(failure))
    var unavailableState = WorkspaceSwitcherViewState(
      isPopoverPresented: true,
      renamingWorkspaceID: localWorkspace("workspace-1")
    )
    unavailableState.finishRename(.unavailable(unavailable))

    XCTAssertTrue(failedState.isPopoverPresented)
    XCTAssertEqual(failedState.renamingWorkspaceID, localWorkspace("workspace-1"))
    XCTAssertTrue(unavailableState.isPopoverPresented)
    XCTAssertEqual(unavailableState.renamingWorkspaceID, localWorkspace("workspace-1"))
    XCTAssertEqual(model, workspaceSwitcherModel())
  }

  func testWorkspaceSwitcherFailedCreateSelectRenameDispatchesLeaveProjectionModelsUnchanged()
    throws
  {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    _ = runtime.selectWorkspace("base")
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      workspaceSwitcherModelProvider: { runtime.workspaceStore.workspaceSwitcherModel() }
    )
    let tabStripBefore = projection.model
    let switcherBefore = projection.workspaceSwitcherModel
    let workspaceIDsBefore = runtime.workspaceStore.workspaces.map(\.id)
    let selectedWorkspaceBefore = runtime.workspaceStore.selectedWorkspaceID

    let failedCreate = projection.dispatchWorkspaceAction(
      ActionRequest(id: "workspace.create")
    ) { request, _, _ in
      .failed(workspaceSwitcherFailure(actionID: request.id))
    }
    let unavailableSelect = projection.dispatchWorkspaceAction(
      ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("workspace-1")])
    ) { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Workspace unavailable",
          diagnosticCode: "workspace_unavailable"
        )
      )
    }
    let failedRename = projection.dispatchWorkspaceAction(
      ActionRequest(
        id: "workspace.rename",
        payload: ["workspace_id": .string("workspace-1"), "name": .string("Renamed")]
      )
    ) { request, _, _ in
      .failed(workspaceSwitcherFailure(actionID: request.id))
    }

    XCTAssertEqual(failedCreate, .failed(workspaceSwitcherFailure(actionID: "workspace.create")))
    XCTAssertEqual(
      unavailableSelect,
      .unavailable(
        ActionUnavailable(
          reason: "Workspace unavailable",
          diagnosticCode: "workspace_unavailable"
        )
      )
    )
    XCTAssertEqual(failedRename, .failed(workspaceSwitcherFailure(actionID: "workspace.rename")))
    XCTAssertEqual(projection.model, tabStripBefore)
    XCTAssertEqual(projection.workspaceSwitcherModel, switcherBefore)
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), workspaceIDsBefore)
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, selectedWorkspaceBefore)
  }

  func testWorkspaceSwitcherDeleteConfirmationCancelLeavesProjectionStateUnchanged() throws {
    let prompt = ActionConfirmationPrompt(
      id: "close-pane-1",
      title: "Close terminal?",
      message: "A terminal is still running.",
      destructive: true
    )
    let model = WorkspaceSwitcherModel(
      localWorkspaces: [
        .init(
          id: "base",
          name: "base",
          isDefault: true
        ),
        .init(
          id: "workspace-1",
          name: "Feature",
          isDefault: false
        ),
      ],
      selectedWorkspaceID: "workspace-1"
    )
    let before = model
    var confirmations: [ActionDispatchConfirmation] = []

    let result = model.perform(
      .delete(localWorkspace("workspace-1")),
      confirmation: .none,
      dispatchLocal: { _, confirmation in
        confirmations.append(confirmation)
        return .requiresConfirmation(prompt)
      }
    )

    XCTAssertEqual(result, .requiresConfirmation(prompt))
    XCTAssertEqual(model, before)
    XCTAssertEqual(confirmations, [.none])
  }

  func testWorkspaceSwitcherDeleteConfirmationConfirmRedispatchesSameRequest() {
    let prompt = ActionConfirmationPrompt(
      id: "close-pane-1",
      title: "Close terminal?",
      message: "A terminal is still running.",
      destructive: true
    )
    let model = WorkspaceSwitcherModel(
      localWorkspaces: [
        .init(
          id: "workspace-1",
          name: "Feature",
          isDefault: false
        )
      ],
      selectedWorkspaceID: "workspace-1"
    )
    var calls: [(ActionRequest, ActionDispatchConfirmation)] = []

    _ = model.perform(
      .delete(localWorkspace("workspace-1")),
      confirmation: .none,
      dispatchLocal: { request, confirmation in
        calls.append((request, confirmation))
        return .requiresConfirmation(prompt)
      }
    )
    _ = model.perform(
      .delete(localWorkspace("workspace-1")),
      confirmation: .confirmed(prompt.id),
      dispatchLocal: { request, confirmation in
        calls.append((request, confirmation))
        return .succeeded(ActionDispatchReceipt(actionID: "workspace.delete"))
      }
    )

    let request = ActionRequest(
      id: "workspace.delete", payload: ["workspace_id": .string("workspace-1")]
    )
    XCTAssertEqual(calls.map(\.0), [request, request])
    XCTAssertEqual(calls.map(\.1), [.none, .confirmed(prompt.id)])
  }

  func testWorkspaceSwitcherProjectionProvidesDisplayOrderedWorkspaceModel() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    _ = runtime.createWorkspace(name: "Docs")
    _ = runtime.selectWorkspace("workspace-1")
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      workspaceSwitcherModelProvider: { runtime.workspaceStore.workspaceSwitcherModel() }
    )

    XCTAssertEqual(
      projection.workspaceSwitcherModel?.items.map(\.name), ["base", "Feature", "Docs"])
    XCTAssertEqual(projection.workspaceSwitcherModel?.selectedWorkspaceID, "workspace-1")
    XCTAssertEqual(projection.workspaceSwitcherModel?.selectedItem?.name, "Feature")
  }

  func testWorkspaceSwitcherRefreshesInactiveWorkspaceNameFromRenameSheet() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Workspace 2")
    _ = runtime.selectWorkspace("base")
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      workspaceSwitcherModelProvider: { runtime.workspaceStore.workspaceSwitcherModel() }
    )
    let controller = WindowAppearanceController(recorder: InMemoryLifecycleRecorder())
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
      styleMask: [.titled, .closable], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    defer { window.close() }
    controller.apply(
      to: window,
      workspaceSwitcherModel: { projection.workspaceSwitcherModel ?? .placeholder },
      workspaceTabStripModel: { projection.model }
    )
    let accessory = try XCTUnwrap(window.titlebarAccessoryViewControllers.first)
    let hostingView = try XCTUnwrap(
      accessory.view as? NSHostingView<TitlebarWorkspaceNavigationView>
    )
    XCTAssertEqual(
      hostingView.rootView.workspaceSwitcherModel.items.map(\.name),
      [
        "base", "Workspace 2",
      ])

    let sheet = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 280, height: 100),
      styleMask: [.titled], backing: .buffered, defer: false
    )
    window.beginSheet(sheet)
    defer { window.endSheet(sheet) }
    XCTAssertTrue(sheet.sheetParent === window)
    let observer = makeWorkspaceTabDispatchObserver(
      projectionProvider: { projection },
      onProjectionRefresh: {
        controller.refreshAppManagedTitlebarAccessory(for: sheet)
      }
    )
    let result = hostingView.rootView.workspaceSwitcherModel.perform(
      .rename(localWorkspace("workspace-1"), name: "renamed146"), confirmation: .none
    ) { request, confirmation in
      let result = projection.dispatchWorkspaceAction(request, confirmation: confirmation) {
        runtime.actionDispatcher.dispatch($0, context: $1, confirmation: $2)
      }
      observer(request, result)
      return result
    }

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace.rename")))
    XCTAssertEqual(projection.workspaceSwitcherModel?.items.map(\.name), ["base", "renamed146"])
    XCTAssertEqual(hostingView.rootView.workspaceSwitcherModel.selectedWorkspaceID, "base")
    XCTAssertEqual(
      hostingView.rootView.workspaceSwitcherModel.items.map(\.name),
      [
        "base", "renamed146",
      ])
  }

  func testWorkspaceSwitcherDeletePromptCancelLeavesRuntimeProjectionStateUnchanged() throws {
    let adapter = AppShellWorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let prompt = appShellWorkspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      tabStoreForTab: { runtime.tabStore(containing: $0) },
      workspaceSwitcherModelProvider: { runtime.workspaceStore.workspaceSwitcherModel() }
    )
    let model = try XCTUnwrap(projection.workspaceSwitcherModel)
    let workspaceIDsBefore = runtime.workspaceStore.workspaces.map(\.id)
    let selectedWorkspaceBefore = runtime.workspaceStore.selectedWorkspaceID
    let tabStripBefore = projection.model
    let switcherBefore = projection.workspaceSwitcherModel
    let surfaceBefore = try XCTUnwrap(projection.selectedBonsplitSurface())

    let result = model.perform(.delete(localWorkspace("workspace-1")), confirmation: .none) {
      request, confirmation in
      projection.dispatchWorkspaceAction(request, confirmation: confirmation) {
        runtime.actionDispatcher.dispatch($0, context: $1, confirmation: $2)
      }
    }

    guard case .requiresConfirmation(let confirmation) = result else {
      return XCTFail("Expected terminal close confirmation")
    }
    XCTAssertEqual(confirmation.message, prompt.message)
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), workspaceIDsBefore)
    XCTAssertEqual(runtime.workspaceStore.selectedWorkspaceID, selectedWorkspaceBefore)
    XCTAssertEqual(projection.model, tabStripBefore)
    XCTAssertEqual(projection.workspaceSwitcherModel, switcherBefore)
    XCTAssertTrue(projection.selectedBonsplitSurface() === surfaceBefore)
    XCTAssertTrue(adapter.destroyedPaneContentIDs.isEmpty)
    XCTAssertEqual(adapter.closeRequests.map(\.reason), [.userRequested])
  }

  func testWorkspaceSwitcherConfirmedDeleteUsesRuntimeTerminalCloseLifecycle() throws {
    let adapter = AppShellWorkspaceDeletionTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.createWorkspace(name: "Feature")
    let paneID = try prepareSelectedWorkspaceTerminal(in: runtime)
    let prompt = appShellWorkspaceDeletionClosePrompt(id: "workspace-delete-\(paneID.rawValue)")
    adapter.closeResults[paneID] = .requiresConfirmation(prompt)
    let projection = WorkspaceTabActionContextProjection(
      selectedTabStore: { runtime.selectedWorkspaceTabStore },
      tabStoreForTab: { runtime.tabStore(containing: $0) },
      workspaceSwitcherModelProvider: { runtime.workspaceStore.workspaceSwitcherModel() }
    )
    let model = try XCTUnwrap(projection.workspaceSwitcherModel)

    let firstResult = model.perform(.delete(localWorkspace("workspace-1")), confirmation: .none) {
      request, confirmation in
      projection.dispatchWorkspaceAction(request, confirmation: confirmation) {
        runtime.actionDispatcher.dispatch($0, context: $1, confirmation: $2)
      }
    }
    guard case .requiresConfirmation(let confirmation) = firstResult else {
      return XCTFail("Expected terminal close confirmation")
    }
    adapter.closeResults[paneID] = .closed(paneID)
    let confirmedResult = model.perform(
      .delete(localWorkspace("workspace-1")),
      confirmation: .confirmed(confirmation.id)
    ) { request, confirmation in
      projection.dispatchWorkspaceAction(request, confirmation: confirmation) {
        runtime.actionDispatcher.dispatch($0, context: $1, confirmation: $2)
      }
    }

    XCTAssertEqual(confirmedResult, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    XCTAssertEqual(
      adapter.closeRequests.map(\.reason), [.userRequested, .userConfirmed(prompt.id)])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [paneID])
    XCTAssertEqual(runtime.workspaceStore.workspaces.map(\.id), ["base"])
    XCTAssertEqual(projection.workspaceSwitcherModel?.items.map(\.id.resourceID), ["base"])
  }

}
private func workspaceSwitcherModel() -> WorkspaceSwitcherModel {
  WorkspaceSwitcherModel(
    localWorkspaces: [
      .init(
        id: "base",
        name: "base",
        isDefault: true
      ),
      .init(
        id: "workspace-1",
        name: "Feature",
        isDefault: false
      ),
    ],
    selectedWorkspaceID: "base"
  )
}

private func workspaceSwitcherFailure(actionID: ActionID) -> ActionDispatchFailure {
  ActionDispatchFailure(
    message: "Dispatch failed",
    diagnostic: ActionDispatchDiagnostic(
      actionID: actionID,
      domain: .system,
      severity: .error,
      recovery: .retryable,
      message: "Dispatch failed",
      diagnosticCode: "dispatch_failed"
    )
  )
}

@MainActor
private func prepareSelectedWorkspaceTerminal(in runtime: IbudoRuntime) throws -> PaneContentID {
  let tab = try XCTUnwrap(runtime.selectedWorkspaceTabStore.selectedTab)
  let pane = try XCTUnwrap(tab.paneContents.first)
  runtime.terminalRuntimeBootstrap.prepare(pane, in: tab.id)
  return pane.id
}

private func appShellWorkspaceDeletionClosePrompt(
  id: ActionConfirmationID
) -> ActionConfirmationPrompt {
  ActionConfirmationPrompt(
    id: id,
    title: "Close terminal?",
    message: "A terminal is still running.",
    destructive: true
  )
}

@MainActor
private final class AppShellWorkspaceDeletionTerminalAdapter: TerminalRuntimeAdapter,
  TerminalClosePreflightingAdapter
{
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  private(set) var closeRequests: [(paneContentID: PaneContentID, reason: TerminalCloseReason)] =
    []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private var handles: Set<PaneContentID> = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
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
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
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

private final class ActionRequestRecorder {
  private(set) var requests: [ActionRequest] = []

  func record(_ request: ActionRequest) -> ActionDispatchResult {
    requests.append(request)
    return .succeeded(ActionDispatchReceipt(actionID: request.id))
  }
}

private func localWorkspace(_ id: String) -> ServerResourceReference {
  ServerResourceReference(serverID: "local", resourceID: id)
}
