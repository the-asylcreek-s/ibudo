import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testOpenRenameModalSetsTheSwitcherIntentForTheNamedMachine() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let feature = try XCTUnwrap(runtime.workspaceStore.workspaces.first { !$0.isDefault })
    let defaultWorkspace = try XCTUnwrap(runtime.workspaceStore.workspaces.first(where: \.isDefault))
    func open(_ id: WorkspaceID, server: String) -> ActionDispatchResult {
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "workspace.open_rename_modal",
          payload: ["workspace_id": .string(id.rawValue), "server": .string(server)]),
        context: runtime.currentActionContext(focusedWindowID: "window-1"))
    }

    XCTAssertEqual(
      open(feature.id, server: "local"),
      .succeeded(ActionDispatchReceipt(actionID: "workspace.open_rename_modal")))
    XCTAssertEqual(
      runtime.workspaceRenameIntent.requested,
      ServerResourceReference(
        serverID: runtime.workspaceStore.workspaceSwitcherModel().local.id,
        resourceID: feature.id.rawValue))

    runtime.workspaceRenameIntent.clear()
    guard case .unavailable = open(defaultWorkspace.id, server: "local") else {
      return XCTFail("The default workspace cannot be renamed")
    }
    guard case .unavailable(let unknown) = open(feature.id, server: "nowhere") else {
      return XCTFail("An unknown machine must refuse")
    }
    XCTAssertEqual(unknown.diagnosticCode, "unknown_server")
    XCTAssertNil(runtime.workspaceRenameIntent.requested)
  }

  func testOpenRenameModalWithoutAWorkspaceIsAboutTheOneBeingShown() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    let rename = ActionRequest(id: "workspace.open_rename_modal")
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    XCTAssertNotEqual(
      runtime.actionDispatcher.availability(rename, context: context), .available,
      "The default workspace cannot be renamed")

    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let feature = try XCTUnwrap(runtime.workspaceStore.workspaces.first { !$0.isDefault })
    _ = runtime.workspaceStore.selectWorkspace(feature.id)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(rename, context: context),
      .succeeded(ActionDispatchReceipt(actionID: rename.id)))
    XCTAssertEqual(runtime.workspaceRenameIntent.requested?.resourceID, feature.id.rawValue)
  }

  func testRenameAndDeleteAcceptTheLocalServerPayload() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceIDGenerator: .deterministic(prefix: "workspace")
    )
    _ = runtime.workspaceStore.createWorkspace(name: "Feature")
    let feature = try XCTUnwrap(runtime.workspaceStore.workspaces.first { !$0.isDefault })
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let payload: [String: ActionPayload] = [
      "workspace_id": .string(feature.id.rawValue), "server": .string("local"),
    ]

    let renamed = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace.rename", payload: payload.merging(["name": .string("Renamed")]) { $1 }),
      context: context)
    // The payload is accepted and the rename goes to the session stream, which this runtime lacks.
    XCTAssertEqual(TitleOrderCase.diagnostic(of: renamed), "session_unavailable")
    XCTAssertEqual(runtime.workspaceStore.workspaces.first { $0.id == feature.id }?.name, "Feature")

    guard
      case .unavailable(let unknown) = runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "workspace.delete", payload: payload.merging(["server": .string("nowhere")]) { $1 }),
        context: context)
    else { return XCTFail("An unknown machine must refuse") }
    XCTAssertEqual(unknown.diagnosticCode, "unknown_server")

    let deleted = try await runtime.dispatchThroughServer(
      ActionRequest(id: "workspace.delete", payload: payload), context: context)
    XCTAssertEqual(deleted, .succeeded(ActionDispatchReceipt(actionID: "workspace.delete")))
    XCTAssertNil(runtime.workspaceStore.workspaces.first { $0.id == feature.id })
  }
}
