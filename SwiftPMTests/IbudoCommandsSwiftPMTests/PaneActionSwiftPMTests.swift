import IbudoCommands
import IbudoCore
import Testing

struct PaneActionSwiftPMTests {
  @Test
  func paneOperationAvailabilityIsUnavailableWithoutPaneRuntime() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)

    let unavailableRuntime = ActionUnavailable(
      reason: "Pane operation runtime is not available yet.",
      diagnosticCode: "missing_pane_operation_runtime"
    )

    expectEqual(
      try #require(registry.descriptor(for: "pane.split_right")).availability(
        ActionRequest(id: "pane.split_right"), ActionContextSnapshot()),
      .unavailable(unavailableRuntime))
    expectEqual(
      try #require(registry.descriptor(for: "workspace_tab.next")).availability(
        ActionRequest(id: "workspace_tab.next"), ActionContextSnapshot()),
      .unavailable(unavailableRuntime))
  }

  @Test
  func paneOperationActionsAreRegistered() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)

    let expected: [ActionID] = [
      "terminal.new_pane",
      "pane.split_right",
      "pane.split_down",
      "pane.close",
      "pane.focus",
      "pane.focus_in_slot",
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
      "pane.copy_id",
      "workspace_tab.next",
      "workspace_tab.previous",
      "workspace_tab.goto",
    ]

    for actionID in expected {
      expectNotNil(registry.descriptor(for: actionID), actionID.rawValue)
    }

    expectNil(registry.descriptor(for: "workspace_tab.first"))
    expectNil(registry.descriptor(for: "workspace_tab.last"))
  }

  @Test
  func copyPaneIDIsAPaneContextAction() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)
    let descriptor = try #require(registry.descriptor(for: "pane.copy_id"))

    expectEqual(descriptor.title, "Copy Pane ID")
    expectEqual(descriptor.category, .pane)
    expectEqual(descriptor.context, .pane)
    expectEqual(descriptor.sideEffects.contains(.mutatesExternalState), true)
  }

  @Test
  func newTerminalPaneIsAWorkspaceTabSessionMutation() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)
    let descriptor = try #require(registry.descriptor(for: "terminal.new_pane"))

    expectEqual(descriptor.title, "New Terminal Pane")
    expectEqual(descriptor.category, .terminal)
    expectEqual(descriptor.context, .workspaceTab)
    expectEqual(descriptor.payloadSchema.fields.isEmpty, true)
    expectEqual(descriptor.sideEffects.contains(.mutatesSession), true)
  }

  @Test
  func workspaceTabGotoRequiresNumericIndexPayload() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)
    let descriptor = try #require(registry.descriptor(for: "workspace_tab.goto"))

    expectEqual(descriptor.title, "Go to Workspace Tab")
    expectEqual(descriptor.category, .workspaceTab)
    expectEqual(descriptor.context, .workspaceTab)
    expectEqual(descriptor.payloadSchema.fields.keys.sorted(), ["index"])
    expectEqual(descriptor.payloadSchema.fields["index"]?.valueType, .number)
    expectEqual(descriptor.payloadSchema.fields["index"]?.isRequired, true)
    expectEqual(descriptor.sideEffects.contains(.mutatesSession), true)
  }

  @Test
  func paneFocusInSlotRequiresNumericIndexPayload() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)
    let descriptor = try #require(registry.descriptor(for: "pane.focus_in_slot"))

    expectEqual(descriptor.title, "Focus Pane in Slot")
    expectEqual(descriptor.category, .pane)
    expectEqual(descriptor.context, .workspaceTab)
    expectEqual(
      descriptor.payloadSchema.fields.keys.sorted(), ["index", "pane_id", "workspace_tab_id"])
    expectEqual(descriptor.payloadSchema.fields["index"]?.valueType, .number)
    expectEqual(descriptor.payloadSchema.fields["index"]?.isRequired, true)
    expectEqual(descriptor.payloadSchema.fields["workspace_tab_id"]?.valueType, .string)
    expectEqual(descriptor.payloadSchema.fields["workspace_tab_id"]?.isRequired, false)
    expectEqual(descriptor.payloadSchema.fields["pane_id"]?.valueType, .string)
    expectEqual(descriptor.payloadSchema.fields["pane_id"]?.isRequired, false)
    expectEqual(descriptor.sideEffects.contains(.mutatesSession), true)

    switch registry.validate(
      ActionRequest(id: "pane.focus_in_slot", payload: ["index": .string("1")])
    ) {
    case .valid(let success):
      Issue.record("Expected invalid action request, got \(success.canonicalID)")
    case .invalid(let failure):
      expectEqual(
        failure,
        .wrongPayloadType(actionID: "pane.focus_in_slot", key: "index", expected: .number)
      )
    }
  }

  @Test
  func customPaneActionHandlersAreDispatchedPerAction() throws {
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

    expectTrue(splitRightProbe.didCall)
    expectTrue(closeProbe.didCall)
    expectEqual(
      splitRightResult, .succeeded(ActionDispatchReceipt(actionID: "pane.split_right.custom")))
    expectEqual(closeResult, .succeeded(ActionDispatchReceipt(actionID: "pane.close.custom")))
    expectNotEqual(splitRightResult, closeResult)
  }

  @Test
  func dragDropOnlyActionsRequirePayloadSoTheyDoNotAppearAsPlainActionRows() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)

    let reorderDescriptor = try #require(registry.descriptor(for: "pane.reorder_in_slot"))
    let moveToSlotDescriptor = try #require(registry.descriptor(for: "pane.move_to_slot"))
    let splitWithPaneDescriptor = try #require(registry.descriptor(for: "pane.split_with_pane"))

    let reorderFields = reorderDescriptor.payloadSchema.fields
    let moveToSlotFields = moveToSlotDescriptor.payloadSchema.fields
    let splitWithPaneFields = splitWithPaneDescriptor.payloadSchema.fields

    expectTrue(reorderFields["target_index"]?.isRequired == true)
    expectTrue(moveToSlotFields["target_slot_id"]?.isRequired == true)
    expectTrue(splitWithPaneFields["edge"]?.isRequired == true)

    expectTrue(reorderFields["workspace_tab_id"]?.isRequired == true)
    expectTrue(reorderFields["pane_id"]?.isRequired == true)
    expectTrue(moveToSlotFields["workspace_tab_id"]?.isRequired == true)
    expectTrue(moveToSlotFields["pane_id"]?.isRequired == true)
    expectTrue(splitWithPaneFields["workspace_tab_id"]?.isRequired == true)
    expectTrue(splitWithPaneFields["pane_id"]?.isRequired == true)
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
  focusInSlot: @escaping ActionHandler = testPaneUnavailableHandler,
  rename: @escaping ActionHandler = testPaneUnavailableHandler,
  clearTitle: @escaping ActionHandler = testPaneUnavailableHandler,
  toggleMaximize: @escaping ActionHandler = testPaneUnavailableHandler,
  copyID: @escaping ActionHandler = testPaneUnavailableHandler,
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
    focusInSlotAvailability: { _, _ in .available },
    focusInSlot: focusInSlot,
    renameAvailability: { _, _ in .available },
    rename: rename,
    clearTitleAvailability: { _, _ in .available },
    clearTitle: clearTitle,
    toggleMaximizeAvailability: { _, _ in .available },
    toggleMaximize: toggleMaximize,
    copyIDAvailability: { _, _ in .available },
    copyID: copyID,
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
