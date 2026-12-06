import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import XCTest

@testable import IbudoDebug

@MainActor
final class WorkspaceTabActionTests: XCTestCase {
  func testActivityActionsShareSidebarStateAndExplicitRevealStaysOpen() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let dispatcher = try workspaceTabDispatcher(store: store)
    let actions: [(ActionID, PanelModeID, Bool)] = [
      ("workspace_tab.toggle_files_sidebar", .files, true),
      ("workspace_tab.toggle_activity_sidebar", .activity, true),
      ("workspace_tab.toggle_activity_sidebar", .activity, false),
      ("workspace_tab.toggle_activity_sidebar", .activity, true),
      ("workspace_tab.show_activity_sidebar", .activity, true),
      ("workspace_tab.show_activity_sidebar", .activity, true),
      ("workspace_tab.toggle_files_sidebar", .files, true),
      ("workspace_tab.show_activity_sidebar", .activity, true),
    ]
    for (id, mode, visible) in actions {
      XCTAssertEqual(dispatcher.dispatch(ActionRequest(id: id), context: ActionContextSnapshot()),
        .succeeded(ActionDispatchReceipt(actionID: id)))
      XCTAssertEqual(store.selectedTab?.sidebarState.activeMode, mode)
      XCTAssertEqual(store.selectedTab?.sidebarState.isVisible, visible)
    }
    _ = store.createTab()
    XCTAssertFalse(try XCTUnwrap(store.selectedTab).sidebarState.isVisible)
    _ = dispatcher.dispatch(ActionRequest(id: "workspace_tab.toggle_files_sidebar"),
      context: ActionContextSnapshot())
    _ = store.selectTab("tab-1")
    XCTAssertEqual(store.selectedTab?.sidebarState.activeMode, .activity)
    XCTAssertEqual(store.selectedTab?.sidebarState.isVisible, true)
  }

  func testActivityRevealUsesCapturedTabAndNotifiesOnlyWhenPresentationChanges() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    var changedTabs: [WorkspaceTabID] = []
    let registry = try ActionRegistry.builtIns(workspaceTabActions: .storeBacked(
      store, onSidebarChanged: { tabID, _ in changedTabs.append(tabID) }))
    let dispatcher = ActionDispatcher(registry: registry)
    _ = store.createTab()
    let context = ActionContextSnapshot(
      workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Tab 1"))
    for _ in 0..<2 {
      XCTAssertEqual(dispatcher.dispatch(ActionRequest(id: "workspace_tab.show_activity_sidebar"),
        context: context),
        .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.show_activity_sidebar")))
    }
    XCTAssertEqual(store.selectedTabID, "tab-2")
    XCTAssertEqual(store.selectedTab?.sidebarState.isVisible, false)
    XCTAssertEqual(store.tabs.first { $0.id == "tab-1" }?.sidebarState.activeMode, .activity)
    XCTAssertEqual(changedTabs, ["tab-1"])
  }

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

  func testStoreBackedCreateWithoutAServerLeavesTheStoreAlone() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let dispatcher = try workspaceTabDispatcher(store: store)

    let result = dispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"), context: ActionContextSnapshot())

    XCTAssertEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "The tab could not be created.", diagnosticCode: "tab_source_unavailable")))
    XCTAssertEqual(store.tabs.map(\.id), ["tab-1"])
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
