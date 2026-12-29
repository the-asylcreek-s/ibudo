import IbudoCore

public let paneOperationUnavailable = ActionUnavailable(
  reason: "Pane operation runtime is not available yet.",
  diagnosticCode: "missing_pane_operation_runtime"
)
public let paneOperationUnavailableEvaluator: ActionAvailabilityEvaluator = { _, _ in
  .unavailable(paneOperationUnavailable)
}
public let paneOperationUnavailableHandler: ActionHandler = { _, _, _ in
  .unavailable(paneOperationUnavailable)
}

public struct PaneActionHandlers: Sendable {
  public let newTerminalAvailability: ActionAvailabilityEvaluator
  public let newTerminal: ActionHandler
  public let newTerminalAsync: AsyncActionHandler?
  public let splitRightAvailability: ActionAvailabilityEvaluator
  public let splitRight: ActionHandler
  public let splitRightAsync: AsyncActionHandler?
  public let splitDownAvailability: ActionAvailabilityEvaluator
  public let splitDown: ActionHandler
  public let splitDownAsync: AsyncActionHandler?
  public let closeAvailability: ActionAvailabilityEvaluator
  public let close: ActionHandler
  public let closeAsync: AsyncActionHandler?
  public let focusAvailability: ActionAvailabilityEvaluator
  public let focus: ActionHandler
  public let focusLeftAvailability: ActionAvailabilityEvaluator
  public let focusLeft: ActionHandler
  public let focusRightAvailability: ActionAvailabilityEvaluator
  public let focusRight: ActionHandler
  public let focusUpAvailability: ActionAvailabilityEvaluator
  public let focusUp: ActionHandler
  public let focusDownAvailability: ActionAvailabilityEvaluator
  public let focusDown: ActionHandler
  public let moveLeftAvailability: ActionAvailabilityEvaluator
  public let moveLeft: ActionHandler
  public let moveLeftAsync: AsyncActionHandler?
  public let moveRightAvailability: ActionAvailabilityEvaluator
  public let moveRight: ActionHandler
  public let moveRightAsync: AsyncActionHandler?
  public let moveUpAvailability: ActionAvailabilityEvaluator
  public let moveUp: ActionHandler
  public let moveUpAsync: AsyncActionHandler?
  public let moveDownAvailability: ActionAvailabilityEvaluator
  public let moveDown: ActionHandler
  public let moveDownAsync: AsyncActionHandler?
  public let reorderInSlotAvailability: ActionAvailabilityEvaluator
  public let reorderInSlot: ActionHandler
  public let reorderInSlotAsync: AsyncActionHandler?
  public let moveToSlotAvailability: ActionAvailabilityEvaluator
  public let moveToSlot: ActionHandler
  public let moveToSlotAsync: AsyncActionHandler?
  public let splitWithPaneAvailability: ActionAvailabilityEvaluator
  public let splitWithPane: ActionHandler
  public let splitWithPaneAsync: AsyncActionHandler?
  public let focusInSlotAvailability: ActionAvailabilityEvaluator
  public let focusInSlot: ActionHandler
  public let renameAvailability: ActionAvailabilityEvaluator
  public let rename: ActionHandler
  public let renameAsync: AsyncActionHandler?
  public let openRenameModal: ActionHandler
  public let clearTitleAvailability: ActionAvailabilityEvaluator
  public let clearTitle: ActionHandler
  public let clearTitleAsync: AsyncActionHandler?
  /// One handler for the four `pane.resize_…` actions; the request says which way.
  public let resizeAvailability: ActionAvailabilityEvaluator
  public let resize: ActionHandler
  public let balanceAvailability: ActionAvailabilityEvaluator
  public let balance: ActionHandler
  public let toggleMaximizeAvailability: ActionAvailabilityEvaluator
  public let toggleMaximize: ActionHandler
  public let copyIDAvailability: ActionAvailabilityEvaluator
  public let copyID: ActionHandler
  public let tabNextAvailability: ActionAvailabilityEvaluator
  public let tabNext: ActionHandler
  public let tabPreviousAvailability: ActionAvailabilityEvaluator
  public let tabPrevious: ActionHandler
  public let tabGotoAvailability: ActionAvailabilityEvaluator
  public let tabGoto: ActionHandler

  public init(
    newTerminalAvailability: @escaping ActionAvailabilityEvaluator =
      paneOperationUnavailableEvaluator,
    newTerminal: @escaping ActionHandler = paneOperationUnavailableHandler,
    newTerminalAsync: AsyncActionHandler? = nil,
    splitRightAvailability: @escaping ActionAvailabilityEvaluator,
    splitRight: @escaping ActionHandler,
    splitRightAsync: AsyncActionHandler? = nil,
    splitDownAvailability: @escaping ActionAvailabilityEvaluator,
    splitDown: @escaping ActionHandler,
    splitDownAsync: AsyncActionHandler? = nil,
    closeAvailability: @escaping ActionAvailabilityEvaluator,
    close: @escaping ActionHandler,
    closeAsync: AsyncActionHandler? = nil,
    focusAvailability: @escaping ActionAvailabilityEvaluator,
    focus: @escaping ActionHandler,
    focusLeftAvailability: @escaping ActionAvailabilityEvaluator,
    focusLeft: @escaping ActionHandler,
    focusRightAvailability: @escaping ActionAvailabilityEvaluator,
    focusRight: @escaping ActionHandler,
    focusUpAvailability: @escaping ActionAvailabilityEvaluator,
    focusUp: @escaping ActionHandler,
    focusDownAvailability: @escaping ActionAvailabilityEvaluator,
    focusDown: @escaping ActionHandler,
    moveLeftAvailability: @escaping ActionAvailabilityEvaluator,
    moveLeft: @escaping ActionHandler,
    moveLeftAsync: AsyncActionHandler? = nil,
    moveRightAvailability: @escaping ActionAvailabilityEvaluator,
    moveRight: @escaping ActionHandler,
    moveRightAsync: AsyncActionHandler? = nil,
    moveUpAvailability: @escaping ActionAvailabilityEvaluator,
    moveUp: @escaping ActionHandler,
    moveUpAsync: AsyncActionHandler? = nil,
    moveDownAvailability: @escaping ActionAvailabilityEvaluator,
    moveDown: @escaping ActionHandler,
    moveDownAsync: AsyncActionHandler? = nil,
    reorderInSlotAvailability: @escaping ActionAvailabilityEvaluator,
    reorderInSlot: @escaping ActionHandler,
    reorderInSlotAsync: AsyncActionHandler? = nil,
    moveToSlotAvailability: @escaping ActionAvailabilityEvaluator,
    moveToSlot: @escaping ActionHandler,
    moveToSlotAsync: AsyncActionHandler? = nil,
    splitWithPaneAvailability: @escaping ActionAvailabilityEvaluator,
    splitWithPane: @escaping ActionHandler,
    splitWithPaneAsync: AsyncActionHandler? = nil,
    focusInSlotAvailability: @escaping ActionAvailabilityEvaluator =
      paneOperationUnavailableEvaluator,
    focusInSlot: @escaping ActionHandler = paneOperationUnavailableHandler,
    renameAvailability: @escaping ActionAvailabilityEvaluator,
    rename: @escaping ActionHandler,
    renameAsync: AsyncActionHandler? = nil,
    openRenameModal: @escaping ActionHandler = paneOperationUnavailableHandler,
    clearTitleAvailability: @escaping ActionAvailabilityEvaluator,
    clearTitle: @escaping ActionHandler,
    clearTitleAsync: AsyncActionHandler? = nil,
    resizeAvailability: @escaping ActionAvailabilityEvaluator =
      paneOperationUnavailableEvaluator,
    resize: @escaping ActionHandler = paneOperationUnavailableHandler,
    balanceAvailability: @escaping ActionAvailabilityEvaluator =
      paneOperationUnavailableEvaluator,
    balance: @escaping ActionHandler = paneOperationUnavailableHandler,
    toggleMaximizeAvailability: @escaping ActionAvailabilityEvaluator,
    toggleMaximize: @escaping ActionHandler,
    copyIDAvailability: @escaping ActionAvailabilityEvaluator,
    copyID: @escaping ActionHandler,
    tabNextAvailability: @escaping ActionAvailabilityEvaluator,
    tabNext: @escaping ActionHandler,
    tabPreviousAvailability: @escaping ActionAvailabilityEvaluator,
    tabPrevious: @escaping ActionHandler,
    tabGotoAvailability: @escaping ActionAvailabilityEvaluator,
    tabGoto: @escaping ActionHandler
  ) {
    self.newTerminalAvailability = newTerminalAvailability
    self.newTerminal = newTerminal
    self.newTerminalAsync = newTerminalAsync
    self.splitRightAvailability = splitRightAvailability
    self.splitRight = splitRight
    self.splitRightAsync = splitRightAsync
    self.splitDownAvailability = splitDownAvailability
    self.splitDown = splitDown
    self.splitDownAsync = splitDownAsync
    self.closeAvailability = closeAvailability
    self.close = close
    self.closeAsync = closeAsync
    self.focusAvailability = focusAvailability
    self.focus = focus
    self.focusLeftAvailability = focusLeftAvailability
    self.focusLeft = focusLeft
    self.focusRightAvailability = focusRightAvailability
    self.focusRight = focusRight
    self.focusUpAvailability = focusUpAvailability
    self.focusUp = focusUp
    self.focusDownAvailability = focusDownAvailability
    self.focusDown = focusDown
    self.moveLeftAvailability = moveLeftAvailability
    self.moveLeft = moveLeft
    self.moveLeftAsync = moveLeftAsync
    self.moveRightAvailability = moveRightAvailability
    self.moveRight = moveRight
    self.moveRightAsync = moveRightAsync
    self.moveUpAvailability = moveUpAvailability
    self.moveUp = moveUp
    self.moveUpAsync = moveUpAsync
    self.moveDownAvailability = moveDownAvailability
    self.moveDown = moveDown
    self.moveDownAsync = moveDownAsync
    self.reorderInSlotAvailability = reorderInSlotAvailability
    self.reorderInSlot = reorderInSlot
    self.reorderInSlotAsync = reorderInSlotAsync
    self.moveToSlotAvailability = moveToSlotAvailability
    self.moveToSlot = moveToSlot
    self.moveToSlotAsync = moveToSlotAsync
    self.splitWithPaneAvailability = splitWithPaneAvailability
    self.splitWithPane = splitWithPane
    self.splitWithPaneAsync = splitWithPaneAsync
    self.focusInSlotAvailability = focusInSlotAvailability
    self.focusInSlot = focusInSlot
    self.renameAvailability = renameAvailability
    self.rename = rename
    self.renameAsync = renameAsync
    self.openRenameModal = openRenameModal
    self.clearTitleAvailability = clearTitleAvailability
    self.clearTitle = clearTitle
    self.clearTitleAsync = clearTitleAsync
    self.resizeAvailability = resizeAvailability
    self.resize = resize
    self.balanceAvailability = balanceAvailability
    self.balance = balance
    self.toggleMaximizeAvailability = toggleMaximizeAvailability
    self.toggleMaximize = toggleMaximize
    self.copyIDAvailability = copyIDAvailability
    self.copyID = copyID
    self.tabNextAvailability = tabNextAvailability
    self.tabNext = tabNext
    self.tabPreviousAvailability = tabPreviousAvailability
    self.tabPrevious = tabPrevious
    self.tabGotoAvailability = tabGotoAvailability
    self.tabGoto = tabGoto
  }

  public init(handler: @escaping ActionHandler) {
    self.init(
      newTerminalAvailability: { _, _ in .available },
      newTerminal: handler,
      splitRightAvailability: { _, _ in .available },
      splitRight: handler,
      splitDownAvailability: { _, _ in .available },
      splitDown: handler,
      closeAvailability: { _, _ in .available },
      close: handler,
      focusAvailability: { _, _ in .available },
      focus: handler,
      focusLeftAvailability: { _, _ in .available },
      focusLeft: handler,
      focusRightAvailability: { _, _ in .available },
      focusRight: handler,
      focusUpAvailability: { _, _ in .available },
      focusUp: handler,
      focusDownAvailability: { _, _ in .available },
      focusDown: handler,
      moveLeftAvailability: { _, _ in .available },
      moveLeft: handler,
      moveRightAvailability: { _, _ in .available },
      moveRight: handler,
      moveUpAvailability: { _, _ in .available },
      moveUp: handler,
      moveDownAvailability: { _, _ in .available },
      moveDown: handler,
      reorderInSlotAvailability: { _, _ in .available },
      reorderInSlot: handler,
      moveToSlotAvailability: { _, _ in .available },
      moveToSlot: handler,
      splitWithPaneAvailability: { _, _ in .available },
      splitWithPane: handler,
      focusInSlotAvailability: { _, _ in .available },
      focusInSlot: handler,
      renameAvailability: { _, _ in .available },
      rename: handler,
      openRenameModal: handler,
      clearTitleAvailability: { _, _ in .available },
      clearTitle: handler,
      resizeAvailability: { _, _ in .available },
      resize: handler,
      balanceAvailability: { _, _ in .available },
      balance: handler,
      toggleMaximizeAvailability: { _, _ in .available },
      toggleMaximize: handler,
      copyIDAvailability: { _, _ in .available },
      copyID: handler,
      tabNextAvailability: { _, _ in .available },
      tabNext: handler,
      tabPreviousAvailability: { _, _ in .available },
      tabPrevious: handler,
      tabGotoAvailability: { _, _ in .available },
      tabGoto: handler)
  }

  public static let unavailable = PaneActionHandlers(
    newTerminalAvailability: paneOperationUnavailableEvaluator,
    newTerminal: paneOperationUnavailableHandler,
    splitRightAvailability: paneOperationUnavailableEvaluator,
    splitRight: paneOperationUnavailableHandler,
    splitDownAvailability: paneOperationUnavailableEvaluator,
    splitDown: paneOperationUnavailableHandler,
    closeAvailability: paneOperationUnavailableEvaluator,
    close: paneOperationUnavailableHandler,
    focusAvailability: paneOperationUnavailableEvaluator,
    focus: paneOperationUnavailableHandler,
    focusLeftAvailability: paneOperationUnavailableEvaluator,
    focusLeft: paneOperationUnavailableHandler,
    focusRightAvailability: paneOperationUnavailableEvaluator,
    focusRight: paneOperationUnavailableHandler,
    focusUpAvailability: paneOperationUnavailableEvaluator,
    focusUp: paneOperationUnavailableHandler,
    focusDownAvailability: paneOperationUnavailableEvaluator,
    focusDown: paneOperationUnavailableHandler,
    moveLeftAvailability: paneOperationUnavailableEvaluator,
    moveLeft: paneOperationUnavailableHandler,
    moveRightAvailability: paneOperationUnavailableEvaluator,
    moveRight: paneOperationUnavailableHandler,
    moveUpAvailability: paneOperationUnavailableEvaluator,
    moveUp: paneOperationUnavailableHandler,
    moveDownAvailability: paneOperationUnavailableEvaluator,
    moveDown: paneOperationUnavailableHandler,
    reorderInSlotAvailability: paneOperationUnavailableEvaluator,
    reorderInSlot: paneOperationUnavailableHandler,
    moveToSlotAvailability: paneOperationUnavailableEvaluator,
    moveToSlot: paneOperationUnavailableHandler,
    splitWithPaneAvailability: paneOperationUnavailableEvaluator,
    splitWithPane: paneOperationUnavailableHandler,
    focusInSlotAvailability: paneOperationUnavailableEvaluator,
    focusInSlot: paneOperationUnavailableHandler,
    renameAvailability: paneOperationUnavailableEvaluator,
    rename: paneOperationUnavailableHandler,
    clearTitleAvailability: paneOperationUnavailableEvaluator,
    clearTitle: paneOperationUnavailableHandler,
    toggleMaximizeAvailability: paneOperationUnavailableEvaluator,
    toggleMaximize: paneOperationUnavailableHandler,
    copyIDAvailability: paneOperationUnavailableEvaluator,
    copyID: paneOperationUnavailableHandler,
    tabNextAvailability: paneOperationUnavailableEvaluator,
    tabNext: paneOperationUnavailableHandler,
    tabPreviousAvailability: paneOperationUnavailableEvaluator,
    tabPrevious: paneOperationUnavailableHandler,
    tabGotoAvailability: paneOperationUnavailableEvaluator,
    tabGoto: paneOperationUnavailableHandler)
}
