import IbudoCommands
import IbudoCore
import XCTest

final class PaneActionTests: XCTestCase {
  func testPaneOperationAvailabilityIsUnavailableWithoutPaneRuntime() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)

    let unavailableRuntime = ActionUnavailable(
      reason: "Pane operation runtime is not available yet.",
      diagnosticCode: "missing_pane_operation_runtime"
    )

    XCTAssertEqual(
      try XCTUnwrap(registry.descriptor(for: "pane.split_right")).availability(
        ActionRequest(id: "pane.split_right"), ActionContextSnapshot()),
      .unavailable(unavailableRuntime))
    XCTAssertEqual(
      try XCTUnwrap(registry.descriptor(for: "workspace_tab.next")).availability(
        ActionRequest(id: "workspace_tab.next"), ActionContextSnapshot()),
      .unavailable(unavailableRuntime))
  }

  func testPaneOperationActionsAreRegistered() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)

    let expected: [ActionID] = [
      "pane.split_right",
      "pane.split_down",
      "pane.close",
      "pane.focus",
      "pane.focus_left",
      "pane.focus_right",
      "pane.focus_up",
      "pane.focus_down",
      "pane.move_left",
      "pane.move_right",
      "pane.move_up",
      "pane.move_down",
      "pane.reorder_in_slot",
      "pane.move_to_slot",
      "pane.split_with_pane",
      "pane.rename",
      "pane.clear_title",
      "pane.toggle_maximize",
      "workspace_tab.next",
      "workspace_tab.previous",
      "workspace_tab.goto",
    ]

    for actionID in expected {
      XCTAssertNotNil(registry.descriptor(for: actionID), actionID.rawValue)
    }

    XCTAssertNil(registry.descriptor(for: "workspace_tab.first"))
    XCTAssertNil(registry.descriptor(for: "workspace_tab.last"))
  }

  func testWorkspaceTabGotoRequiresNumericIndexPayload() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)
    let descriptor = try XCTUnwrap(registry.descriptor(for: "workspace_tab.goto"))

    XCTAssertEqual(descriptor.title, "Go to Workspace Tab")
    XCTAssertEqual(descriptor.category, .workspaceTab)
    XCTAssertEqual(descriptor.context, .workspaceTab)
    XCTAssertEqual(descriptor.payloadSchema.fields.keys.sorted(), ["index"])
    XCTAssertEqual(descriptor.payloadSchema.fields["index"]?.valueType, .number)
    XCTAssertEqual(descriptor.payloadSchema.fields["index"]?.isRequired, true)
    XCTAssertEqual(descriptor.sideEffects.contains(.mutatesSession), true)
  }

  func testCustomPaneActionHandlersAreDispatchedPerAction() throws {
    let splitRightProbe = PaneActionExecutionProbe()
    let closeProbe = PaneActionExecutionProbe()

    let paneActions = paneActionHandlers(
      splitRight: { _, _, _ in
        splitRightProbe.call()
        return .succeeded(ActionDispatchReceipt(actionID: "pane.split_right.custom"))
      },
      close: { _, _, _ in
        closeProbe.call()
        return .succeeded(ActionDispatchReceipt(actionID: "pane.close.custom"))
      }
    )
    let registry = try ActionRegistry.builtIns(paneActions: paneActions)
    let dispatcher = ActionDispatcher(registry: registry)

    let splitRightResult = dispatcher.dispatch(
      ActionRequest(id: "pane.split_right"), context: ActionContextSnapshot())
    let closeResult = dispatcher.dispatch(
      ActionRequest(id: "pane.close"), context: ActionContextSnapshot())

    XCTAssertTrue(splitRightProbe.didCall)
    XCTAssertTrue(closeProbe.didCall)
    XCTAssertEqual(
      splitRightResult, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right.custom")))
    XCTAssertEqual(closeResult, .succeeded(ActionDispatchReceipt(actionID: "pane.close.custom")))
    XCTAssertNotEqual(splitRightResult, closeResult)
  }

  func testDragDropOnlyActionsRequirePayloadSoTheyDoNotAppearAsPlainActionRows() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)

    let reorderDescriptor = try XCTUnwrap(registry.descriptor(for: "pane.reorder_in_slot"))
    let moveToSlotDescriptor = try XCTUnwrap(registry.descriptor(for: "pane.move_to_slot"))
    let splitWithPaneDescriptor = try XCTUnwrap(registry.descriptor(for: "pane.split_with_pane"))

    let reorderFields = try XCTUnwrap(reorderDescriptor.payloadSchema.fields)
    let moveToSlotFields = try XCTUnwrap(moveToSlotDescriptor.payloadSchema.fields)
    let splitWithPaneFields = try XCTUnwrap(splitWithPaneDescriptor.payloadSchema.fields)

    XCTAssertTrue(reorderFields["target_index"]?.isRequired == true)
    XCTAssertTrue(moveToSlotFields["target_slot_id"]?.isRequired == true)
    XCTAssertTrue(splitWithPaneFields["edge"]?.isRequired == true)

    XCTAssertTrue(reorderFields["workspace_tab_id"]?.isRequired == true)
    XCTAssertTrue(reorderFields["pane_id"]?.isRequired == true)
    XCTAssertTrue(moveToSlotFields["workspace_tab_id"]?.isRequired == true)
    XCTAssertTrue(moveToSlotFields["pane_id"]?.isRequired == true)
    XCTAssertTrue(splitWithPaneFields["workspace_tab_id"]?.isRequired == true)
    XCTAssertTrue(splitWithPaneFields["pane_id"]?.isRequired == true)
  }
}

final class PaneActionExecutionProbe: @unchecked Sendable {
  private(set) var didCall = false

  func call() {
    didCall = true
  }
}

private func paneActionHandlers(
  splitRight: @escaping ActionHandler = testPaneUnavailableHandler,
  splitDown: @escaping ActionHandler = testPaneUnavailableHandler,
  close: @escaping ActionHandler = testPaneUnavailableHandler,
  focus: @escaping ActionHandler = testPaneUnavailableHandler,
  focusLeft: @escaping ActionHandler = testPaneUnavailableHandler,
  focusRight: @escaping ActionHandler = testPaneUnavailableHandler,
  focusUp: @escaping ActionHandler = testPaneUnavailableHandler,
  focusDown: @escaping ActionHandler = testPaneUnavailableHandler,
  moveLeft: @escaping ActionHandler = testPaneUnavailableHandler,
  moveRight: @escaping ActionHandler = testPaneUnavailableHandler,
  moveUp: @escaping ActionHandler = testPaneUnavailableHandler,
  moveDown: @escaping ActionHandler = testPaneUnavailableHandler,
  reorderInSlot: @escaping ActionHandler = testPaneUnavailableHandler,
  moveToSlot: @escaping ActionHandler = testPaneUnavailableHandler,
  splitWithPane: @escaping ActionHandler = testPaneUnavailableHandler,
  rename: @escaping ActionHandler = testPaneUnavailableHandler,
  clearTitle: @escaping ActionHandler = testPaneUnavailableHandler,
  toggleMaximize: @escaping ActionHandler = testPaneUnavailableHandler,
  tabNext: @escaping ActionHandler = testPaneUnavailableHandler,
  tabPrevious: @escaping ActionHandler = testPaneUnavailableHandler,
  tabGoto: @escaping ActionHandler = testPaneUnavailableHandler
) -> PaneActionHandlers {
  PaneActionHandlers(
    splitRightAvailability: { _, _ in .available },
    splitRight: splitRight,
    splitDownAvailability: { _, _ in .available },
    splitDown: splitDown,
    closeAvailability: { _, _ in .available },
    close: close,
    focusAvailability: { _, _ in .available },
    focus: focus,
    focusLeftAvailability: { _, _ in .available },
    focusLeft: focusLeft,
    focusRightAvailability: { _, _ in .available },
    focusRight: focusRight,
    focusUpAvailability: { _, _ in .available },
    focusUp: focusUp,
    focusDownAvailability: { _, _ in .available },
    focusDown: focusDown,
    moveLeftAvailability: { _, _ in .available },
    moveLeft: moveLeft,
    moveRightAvailability: { _, _ in .available },
    moveRight: moveRight,
    moveUpAvailability: { _, _ in .available },
    moveUp: moveUp,
    moveDownAvailability: { _, _ in .available },
    moveDown: moveDown,
    reorderInSlotAvailability: { _, _ in .available },
    reorderInSlot: reorderInSlot,
    moveToSlotAvailability: { _, _ in .available },
    moveToSlot: moveToSlot,
    splitWithPaneAvailability: { _, _ in .available },
    splitWithPane: splitWithPane,
    renameAvailability: { _, _ in .available },
    rename: rename,
    clearTitleAvailability: { _, _ in .available },
    clearTitle: clearTitle,
    toggleMaximizeAvailability: { _, _ in .available },
    toggleMaximize: toggleMaximize,
    tabNextAvailability: { _, _ in .available },
    tabNext: tabNext,
    tabPreviousAvailability: { _, _ in .available },
    tabPrevious: tabPrevious,
    tabGotoAvailability: { _, _ in .available },
    tabGoto: tabGoto
  )
}

private let testPaneUnavailable = ActionUnavailable(
  reason: "Pane action not configured in test.",
  diagnosticCode: "pane_action_test_missing"
)
private let testPaneUnavailableHandler: ActionHandler = { _, _, _ in
  .unavailable(testPaneUnavailable)
}
