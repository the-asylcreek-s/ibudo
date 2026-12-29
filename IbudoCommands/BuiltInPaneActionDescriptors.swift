import Foundation
import IbudoCore

public enum PaneActionPayloadConstraints {
  public static let focusInSlotIndices = 1...9
  public static let slotTargetIndexActions: Set<ActionID> = [
    "pane.move_to_slot", "pane.reorder_in_slot",
  ]
}

extension BuiltInActions {
  private static let optionalPaneTargetPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string, required: false),
    "pane_id": ActionPayloadField(.string, required: false),
  ])

  private static let requiredPaneTargetPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string),
    "pane_id": ActionPayloadField(.string),
  ])

  private static let paneRenamePayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string, required: false),
    "pane_id": ActionPayloadField(.string, required: false),
    "title": ActionPayloadField(.string),
  ])

  private static let paneReorderPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string),
    "pane_id": ActionPayloadField(.string),
    "target_index": ActionPayloadField(.number),
  ])

  private static let paneMoveToSlotPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string),
    "pane_id": ActionPayloadField(.string),
    "target_slot_id": ActionPayloadField(.string),
    "target_index": ActionPayloadField(.number, required: false),
  ])

  private static let paneSplitWithPanePayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string),
    "pane_id": ActionPayloadField(.string),
    "target_slot_id": ActionPayloadField(.string),
    "edge": ActionPayloadField(.string),
  ])

  private static let workspaceTabGotoPayloadSchema = ActionPayloadSchema(fields: [
    "index": ActionPayloadField(.number)
  ])

  private static let paneFocusInSlotPayloadSchema = ActionPayloadSchema(fields: [
    "workspace_tab_id": ActionPayloadField(.string, required: false),
    "pane_id": ActionPayloadField(.string, required: false),
    "index": ActionPayloadField(.number),
  ])

  private static let programOpenPayloadSchema = ActionPayloadSchema(fields: [
    "program": ActionPayloadField(.string),
    "place": ActionPayloadField(.string, required: false),
  ])

  static func programDescriptors(
    programs: @escaping @MainActor @Sendable () -> [TerminalProgram],
    paneActions: PaneActionHandlers,
    tabActions: WorkspaceTabActionHandlers,
    floatingPane: FloatingPaneActionHandlers?
  ) -> [ActionDescriptor] {
    let opening = { @MainActor @Sendable (request: ActionRequest) in
      openProgram(
        request, in: programs(), paneActions: paneActions, tabActions: tabActions,
        floatingPane: floatingPane)
    }
    return [
      descriptor(
        id: "program.open",
        title: "Open Program",
        category: .terminal,
        context: .workspaceTab,
        payloadSchema: programOpenPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: { request, context in
          MainActor.assumeIsolated { opening(request).availability(request, context) }
        },
        asyncHandler: { request, context, confirmation, execute in
          guard let open = opening(request).open else {
            return .unavailable(
              ActionUnavailable(
                reason: "Programs cannot be opened here.", diagnosticCode: "missing_handler"))
          }
          return try await open(request, context, confirmation, execute)
        },
        handler: { _, _, _ in
          .unavailable(
            ActionUnavailable(
              reason: "Open needs the async dispatch.", diagnosticCode: "open_requires_async"))
        }
      )
    ]
  }

  /// The place decides which creation handler opens the program, and whether it can run.
  private static func openProgram(
    _ request: ActionRequest, in programs: [TerminalProgram], paneActions: PaneActionHandlers,
    tabActions: WorkspaceTabActionHandlers, floatingPane: FloatingPaneActionHandlers?
  ) -> (availability: ActionAvailabilityEvaluator, open: AsyncActionHandler?) {
    func refused(_ reason: String, _ code: String) -> (
      availability: ActionAvailabilityEvaluator, open: AsyncActionHandler?
    ) {
      let refusal = ActionUnavailable(reason: reason, diagnosticCode: code)
      return ({ _, _ in .unavailable(refusal) }, { _, _, _, _ in .unavailable(refusal) })
    }
    guard case .string(let id)? = request.payload["program"],
      let program = programs.first(where: { $0.id == id })
    else { return refused("That program isn't set up here.", "program_not_found") }
    var place = program.openIn
    if case .string(let value)? = request.payload["place"] {
      guard let chosen = TerminalProgram.Place(rawValue: value) else {
        return refused(
          "place must be pane, split_right, split_down, tab or floating.", "invalid_request")
      }
      place = chosen
    }
    return switch place {
    case .pane: (paneActions.newTerminalAvailability, paneActions.newTerminalAsync)
    case .splitRight: (paneActions.splitRightAvailability, paneActions.splitRightAsync)
    case .splitDown: (paneActions.splitDownAvailability, paneActions.splitDownAsync)
    case .tab: ({ _, _ in .available }, tabActions.createAsync)
    case .floating:
      (
        { _, _ in
          floatingPane?.canOpen() == true ? .available : .unavailable(floatingPaneAlreadyOpen)
        },
        { request, _, _, execute in
          execute {
            floatingPane?.open(program.id)
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          }
        }
      )
    }
  }

  static func paneActionDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    paneLifecycleDescriptors(actions: actions)
      + paneFocusDescriptors(actions: actions)
      + paneMovementDescriptors(actions: actions)
      + paneArrangementDescriptors(actions: actions)
      + paneSizeDescriptors(actions: actions)
      + paneTitleDescriptors(actions: actions)
      + paneStateDescriptors(actions: actions)
      + workspaceTabNavigationDescriptors(actions: actions)
  }

  private static func paneLifecycleDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "terminal.new_pane",
        title: "New Terminal Pane in Current Slot",
        category: .terminal,
        context: .workspaceTab,
        payloadSchema: ActionPayloadSchema(fields: [
          "cwd": ActionPayloadField(.string, required: false)
        ]),
        sideEffects: [.mutatesSession],
        availability: actions.newTerminalAvailability,
        asyncHandler: actions.newTerminalAsync,
        handler: actions.newTerminal
      ),
      descriptor(
        id: "pane.split_right",
        title: "Split Right",
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.splitRightAvailability,
        asyncHandler: actions.splitRightAsync,
        handler: actions.splitRight
      ),
      descriptor(
        id: "pane.split_down",
        title: "Split Down",
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.splitDownAvailability,
        asyncHandler: actions.splitDownAsync,
        handler: actions.splitDown
      ),
      descriptor(
        id: "pane.close",
        title: "Close Pane",
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.closeAvailability,
        asyncHandler: actions.closeAsync,
        handler: actions.close
      ),
    ]
  }

  private static func paneFocusDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.focus",
        title: "Focus Pane",
        category: .pane,
        context: .pane,
        payloadSchema: requiredPaneTargetPayloadSchema,
        availability: actions.focusAvailability,
        handler: actions.focus
      ),
      descriptor(
        id: "pane.focus_left",
        title: "Focus Slot on the Left",
        keywords: ["split"],
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        availability: actions.focusLeftAvailability,
        handler: actions.focusLeft
      ),
      descriptor(
        id: "pane.focus_right",
        title: "Focus Slot on the Right",
        keywords: ["split"],
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        availability: actions.focusRightAvailability,
        handler: actions.focusRight
      ),
      descriptor(
        id: "pane.focus_up",
        title: "Focus Slot Above",
        keywords: ["split", "up"],
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        availability: actions.focusUpAvailability,
        handler: actions.focusUp
      ),
      descriptor(
        id: "pane.focus_down",
        title: "Focus Slot Below",
        keywords: ["split", "down"],
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        availability: actions.focusDownAvailability,
        handler: actions.focusDown
      ),
    ]
  }

  private static func paneMovementDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.move_left",
        title: "Move Pane to Slot on the Left",
        keywords: ["split"],
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveLeftAvailability,
        asyncHandler: actions.moveLeftAsync,
        handler: actions.moveLeft
      ),
      descriptor(
        id: "pane.move_right",
        title: "Move Pane to Slot on the Right",
        keywords: ["split"],
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveRightAvailability,
        asyncHandler: actions.moveRightAsync,
        handler: actions.moveRight
      ),
      descriptor(
        id: "pane.move_up",
        title: "Move Pane to Slot Above",
        keywords: ["split", "up"],
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveUpAvailability,
        asyncHandler: actions.moveUpAsync,
        handler: actions.moveUp
      ),
      descriptor(
        id: "pane.move_down",
        title: "Move Pane to Slot Below",
        keywords: ["split", "down"],
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveDownAvailability,
        asyncHandler: actions.moveDownAsync,
        handler: actions.moveDown
      ),
    ]
  }

  private static func paneArrangementDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.reorder_in_slot",
        title: "Reorder Pane In Slot",
        category: .pane,
        context: .pane,
        payloadSchema: paneReorderPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.reorderInSlotAvailability,
        asyncHandler: actions.reorderInSlotAsync,
        handler: actions.reorderInSlot
      ),
      descriptor(
        id: "pane.move_to_slot",
        title: "Move Pane To Slot",
        category: .pane,
        context: .pane,
        payloadSchema: paneMoveToSlotPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.moveToSlotAvailability,
        asyncHandler: actions.moveToSlotAsync,
        handler: actions.moveToSlot
      ),
      descriptor(
        id: "pane.split_with_pane",
        title: "Split with Pane",
        category: .pane,
        context: .pane,
        payloadSchema: paneSplitWithPanePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.splitWithPaneAvailability,
        asyncHandler: actions.splitWithPaneAsync,
        handler: actions.splitWithPane
      ),
      descriptor(
        id: "pane.focus_in_slot",
        title: "Go to Pane in Current Slot",
        category: .pane,
        context: .workspaceTab,
        payloadSchema: paneFocusInSlotPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.focusInSlotAvailability,
        handler: actions.focusInSlot
      ),
    ]
  }

  private static func paneTitleDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.rename",
        title: "Rename Pane",
        category: .pane,
        context: .pane,
        payloadSchema: paneRenamePayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.renameAvailability,
        asyncHandler: actions.renameAsync,
        handler: actions.rename
      ),
      descriptor(
        id: "pane.open_rename_modal",
        title: "Rename Pane…",
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        availability: actions.renameAvailability,
        handler: actions.openRenameModal
      ),
      descriptor(
        id: "pane.clear_title",
        title: "Clear Pane Title",
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.clearTitleAvailability,
        asyncHandler: actions.clearTitleAsync,
        handler: actions.clearTitle
      ),
    ]
  }

  private static func paneSizeDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    let resizes = ["Left", "Right", "Up", "Down"].map { direction in
      let id = ActionID("pane.resize_\(direction.lowercased())")
      return descriptor(
        id: id,
        title: "Resize Pane \(direction)",
        keywords: ["split", "border", "divider", "bigger", "smaller", "grow", "shrink"],
        category: .pane,
        context: .pane,
        payloadSchema: ActionPayloadSchema(fields: [
          "workspace_tab_id": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
          "points": ActionPayloadField(.number, required: false),
        ]),
        availability: actions.resizeAvailability,
        paletteOptions: { _ in
          ActionPaletteOptions(
            primaryDisabledReason: nil,
            variants: PaneResizeStep.choices.map { points in
              ActionPaletteVariant(
                title: "Resize \(direction) by \(points) Points",
                request: ActionRequest(id: id, payload: ["points": .number(Double(points))]))
            })
        },
        handler: actions.resize
      )
    }
    return resizes + [
      descriptor(
        id: "pane.balance",
        title: "Make Panes the Same Size",
        keywords: ["split", "border", "divider", "balance", "equal", "even", "resize"],
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        availability: actions.balanceAvailability,
        handler: actions.balance
      )
    ]
  }

  private static func paneStateDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "pane.toggle_maximize",
        title: "Maximize or Restore Pane",
        keywords: ["toggle", "zoom"],
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.toggleMaximizeAvailability,
        handler: actions.toggleMaximize
      ),
      descriptor(
        id: "pane.copy_id",
        title: "Copy Pane ID",
        category: .pane,
        context: .pane,
        payloadSchema: optionalPaneTargetPayloadSchema,
        sideEffects: [.mutatesExternalState],
        availability: actions.copyIDAvailability,
        handler: actions.copyID
      ),
    ]
  }

  private static func workspaceTabNavigationDescriptors(
    actions: PaneActionHandlers
  ) -> [ActionDescriptor] {
    [
      descriptor(
        id: "workspace_tab.next",
        title: "Next Tab",
        keywords: ["workspace"],
        category: .workspaceTab,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: actions.tabNextAvailability,
        handler: actions.tabNext
      ),
      descriptor(
        id: "workspace_tab.previous",
        title: "Previous Tab",
        keywords: ["workspace"],
        category: .workspaceTab,
        context: .workspace,
        sideEffects: [.mutatesSession],
        availability: actions.tabPreviousAvailability,
        handler: actions.tabPrevious
      ),
      descriptor(
        id: "workspace_tab.goto",
        title: "Go to Tab",
        category: .workspaceTab,
        context: .workspaceTab,
        payloadSchema: workspaceTabGotoPayloadSchema,
        sideEffects: [.mutatesSession],
        availability: actions.tabGotoAvailability,
        handler: actions.tabGoto
      ),
    ]
  }
}
