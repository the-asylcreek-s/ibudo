import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoDebug

@MainActor
final class WorkspaceTabActionTests: XCTestCase {
  func testBuiltInRegistryContainsWorkspaceTabActions() throws {
    let registry = try ActionRegistry.builtIns()

    assertWorkspaceTabDescriptor(
      try XCTUnwrap(registry.descriptor(for: "workspace_tab.create")),
      title: "New Tab",
      context: .workspace,
      payloadFields: [:],
      mutatesSession: true
    )
    assertWorkspaceTabDescriptor(
      try XCTUnwrap(registry.descriptor(for: "workspace_tab.select")),
      title: "Select Tab",
      context: .workspaceTab,
      payloadFields: ["workspace_tab_id": .string],
      mutatesSession: false
    )
    assertWorkspaceTabDescriptor(
      try XCTUnwrap(registry.descriptor(for: "workspace_tab.rename")),
      title: "Rename Tab",
      context: .workspaceTab,
      payloadFields: ["title": .string, "workspace_tab_id": .string],
      mutatesSession: true
    )
    assertWorkspaceTabDescriptor(
      try XCTUnwrap(registry.descriptor(for: "workspace_tab.close")),
      title: "Close Tab",
      context: .workspaceTab,
      payloadFields: ["workspace_tab_id": .string],
      mutatesSession: true
    )
  }

  func testDefaultWorkspaceTabHandlersAreUnavailable() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"), context: ActionContextSnapshot())

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Workspace tab runtime is not available yet.",
          diagnosticCode: "missing_workspace_tab_runtime"
        ))
    )
  }

  func testStoreBackedCreateCreatesAndSelectsTabTwo() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let dispatcher = try workspaceTabDispatcher(store: store)

    let result = dispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"), context: ActionContextSnapshot())

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(store.tabs.map(\.id), ["tab-1", "tab-2"])
    XCTAssertEqual(store.selectedTabID, "tab-2")
  }

  func testStoreBackedCloseLastTabIsUnavailable() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let dispatcher = try workspaceTabDispatcher(store: store)

    let result = dispatcher.dispatch(
      ActionRequest(id: "workspace_tab.close", payload: ["workspace_tab_id": .string("tab-1")]),
      context: ActionContextSnapshot()
    )

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Cannot close the last workspace tab.",
          diagnosticCode: "last_workspace_tab"
        ))
    )
  }

  func testStoreBackedMissingRenameTitleFails() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let handler = WorkspaceTabActionHandlers.storeBacked(store).rename

    let result = handler(
      ActionRequest(id: "workspace_tab.rename", payload: ["workspace_tab_id": .string("tab-1")]),
      ActionContextSnapshot(),
      .none
    )

    guard case .failed(let failure) = result else {
      return XCTFail("Expected missing title failure, got \(result)")
    }
    XCTAssertEqual(failure.diagnostic.diagnosticCode, "missing_workspace_tab_title")
  }

  private func workspaceTabDispatcher(store: WorkspaceTabStore) throws -> ActionDispatcher {
    let registry = try ActionRegistry.builtIns(workspaceTabActions: .storeBacked(store))
    return ActionDispatcher(registry: registry)
  }

  private func assertWorkspaceTabDescriptor(
    _ descriptor: ActionDescriptor,
    title: String,
    context: ActionContext,
    payloadFields: [String: ActionPayloadValueType],
    mutatesSession: Bool
  ) {
    XCTAssertEqual(descriptor.title, title)
    XCTAssertEqual(descriptor.category, .workspaceTab)
    XCTAssertEqual(descriptor.category.rawValue, "Tab")
    XCTAssertEqual(descriptor.context, context)
    XCTAssertEqual(descriptor.payloadSchema.fields.keys.sorted(), payloadFields.keys.sorted())
    for (key, valueType) in payloadFields {
      XCTAssertEqual(descriptor.payloadSchema.fields[key]?.valueType, valueType)
      XCTAssertEqual(descriptor.payloadSchema.fields[key]?.isRequired, true)
    }
    XCTAssertEqual(descriptor.sideEffects.contains(.mutatesSession), mutatesSession)
    XCTAssertEqual(
      descriptor.availability(ActionRequest(id: descriptor.id), ActionContextSnapshot()), .available
    )
  }
}
