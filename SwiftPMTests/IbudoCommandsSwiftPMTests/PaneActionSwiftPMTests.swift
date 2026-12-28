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

  @Test @MainActor
  func programOpenUsesTheProgramsPlaceUnlessTheRequestNamesOne() async throws {
    let opened = OpenedPlaces()
    let program = TerminalProgram(
      id: "lazygit", name: "Lazygit", command: "lazygit", openIn: .splitRight)
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        shellActions: .unavailable,
        workspaceTabActions: WorkspaceTabActionHandlers(
          create: testPaneUnavailableHandler, select: testPaneUnavailableHandler,
          rename: testPaneUnavailableHandler, close: testPaneUnavailableHandler,
          createAsync: opened.handler("tab"),
          toggleSnippetsSidebarAvailability: { _, _ in .available },
          toggleSnippetsSidebar: testPaneUnavailableHandler,
          toggleFilesSidebarAvailability: { _, _ in .available },
          toggleFilesSidebar: testPaneUnavailableHandler,
          toggleGitSidebarAvailability: { _, _ in .available },
          toggleGitSidebar: testPaneUnavailableHandler),
        paneActions: paneActionHandlers(splitRightAsync: opened.handler("split_right")),
        programs: { [program] }))
    func open(_ payload: [String: ActionPayload]) async throws -> ActionDispatchResult {
      try await dispatcher.dispatchAsync(
        ActionRequest(id: "program.open", payload: payload), context: ActionContextSnapshot())
    }

    _ = try await open(["program": .string("lazygit")])
    _ = try await open(["program": .string("lazygit"), "place": .string("tab")])
    let unknown = try await open(["program": .string("htop")])

    #expect(opened.places == ["split_right", "tab"])
    guard case .unavailable(let refusal) = unknown else {
      Issue.record("Expected a refusal, got \(unknown)")
      return
    }
    #expect(refusal.diagnosticCode == "program_not_found")
  }

  @Test
  func workspaceTabGotoRequiresNumericIndexPayload() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)
    let descriptor = try #require(registry.descriptor(for: "workspace_tab.goto"))

    expectEqual(descriptor.payloadSchema.fields.keys.sorted(), ["index"])
    expectEqual(descriptor.payloadSchema.fields["index"]?.valueType, .number)
    expectEqual(descriptor.payloadSchema.fields["index"]?.isRequired, true)
    expectEqual(descriptor.sideEffects.contains(.mutatesSession), true)
  }

  @Test
  func paneFocusInSlotRequiresNumericIndexPayload() throws {
    let registry = try ActionRegistry.builtIns(paneActions: .unavailable)
    let descriptor = try #require(registry.descriptor(for: "pane.focus_in_slot"))

    expectEqual(descriptor.title, "Go to Pane in Current Slot")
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

@MainActor
private final class OpenedPlaces {
  var places: [String] = []

  func handler(_ place: String) -> AsyncActionHandler {
    { request, _, _, _ in
      self.places.append(place)
      return .succeeded(ActionDispatchReceipt(actionID: request.id))
    }
  }
}

private func paneActionHandlers(
  splitRightAsync: AsyncActionHandler? = nil,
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
    splitRightAsync: splitRightAsync,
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
