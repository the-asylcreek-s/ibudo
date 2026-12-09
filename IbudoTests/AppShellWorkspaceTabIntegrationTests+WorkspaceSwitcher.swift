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
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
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
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    _ = runtime.workspaceStore.createWorkspace(name: "Docs")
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

  func testWorkspaceListClosesWhenCommandPaletteOpens() throws {
    func navigation(paletteOpen: Bool) -> StatusBarWorkspaceNavigationView {
      StatusBarWorkspaceNavigationView(
        workspaceSwitcherModel: workspaceSwitcherModel(),
        workspaceTabStripModel: .placeholder,
        dispatchWorkspaceAction: { request, _ in
          .succeeded(ActionDispatchReceipt(actionID: request.id))
        },
        dispatchWorkspaceTabAction: { .succeeded(ActionDispatchReceipt(actionID: $0.id)) },
        isCommandPaletteOpen: paletteOpen)
    }
    // SwiftUI builds its accessibility nodes only once enhanced UI is requested.
    let enhancedUI = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    let app = NSApplication.shared
    let previousEnhancedUI = app.accessibilityAttributeValue(enhancedUI)
    app.accessibilitySetValue(true, forAttribute: enhancedUI)
    defer { app.accessibilitySetValue(previousEnhancedUI ?? false, forAttribute: enhancedUI) }

    let host = NSHostingView(rootView: navigation(paletteOpen: false))
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 480, height: 80), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderFront(nil)
    defer { window.close() }
    host.layoutSubtreeIfNeeded()

    func waitUntil(_ condition: () -> Bool) -> Bool {
      for _ in 0..<400 {
        if condition() { return true }
        RunLoop.main.run(until: Date().addingTimeInterval(0.005))
      }
      return condition()
    }
    func node(labelled label: String, in element: Any, depth: Int = 0) -> AnyObject? {
      guard depth < 20 else { return nil }
      let object = element as AnyObject
      if object.accessibilityLabel?() == label { return object }
      let children =
        (object.accessibilityChildren?() ?? []) + ((element as? NSView)?.subviews ?? [])
      return children.lazy.compactMap { node(labelled: label, in: $0, depth: depth + 1) }.first
    }

    let model = workspaceSwitcherModel()
    let trigger = try XCTUnwrap(node(labelled: model.closedButtonAccessibilityTitle, in: host))
    XCTAssertEqual(trigger.accessibilityPerformPress?(), true)
    XCTAssertTrue(
      waitUntil { window.childWindows?.contains { $0.isVisible } == true },
      "Pressing the workspace button should open the list")

    host.rootView = navigation(paletteOpen: true)

    XCTAssertTrue(
      waitUntil { window.childWindows?.contains { $0.isVisible } != true },
      "The workspace list must close when the command palette opens")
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
