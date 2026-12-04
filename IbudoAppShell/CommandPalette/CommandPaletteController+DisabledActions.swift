import IbudoCommands

/// Disabled actions stay visible but never dispatch; their reason is shown as feedback instead.
extension CommandPaletteController {
  /// Every way of running an action (Enter, ⌘1–9, a click, the ⌘K list) goes through this.
  func refuseIfDisabled(_ action: RootSearchAction) -> Bool {
    guard !action.enabled else { return false }
    feedback = reason(of: action)
    return true
  }

  static func listedActions(for row: RootSearchRow) -> [RootSearchAction] {
    ([row.primaryAction] + row.secondaryActions).filter(\.isListed)
  }

  static func listedSecondaryActions(for row: RootSearchRow) -> [RootSearchAction] {
    row.secondaryActions.filter(\.isListed)
  }

  /// Highlighting a disabled action in the ⌘K list shows why; moving to an enabled one clears it.
  func syncDisabledActionFeedback() {
    guard isActionListOpen else { return }
    feedback = highlightedDisabledAction.map(reason(of:))
  }

  func clearDisabledActionFeedback() {
    guard let action = highlightedDisabledAction, feedback == reason(of: action) else { return }
    feedback = nil
  }

  /// Enter should do something, so the list starts on the first runnable action when there is one.
  var firstEnabledActionIndex: Int {
    filteredActionListRows.firstIndex { $0.action.enabled } ?? 0
  }

  func showNoActionsFeedback() {
    feedback = "No actions for this item."
  }

  private var highlightedDisabledAction: RootSearchAction? {
    let rows = filteredActionListRows
    guard rows.indices.contains(actionListSelectedIndex) else { return nil }
    let action = rows[actionListSelectedIndex].action
    return action.enabled ? nil : action
  }

  private func reason(of action: RootSearchAction) -> String {
    action.unavailableReason ?? action.title
  }
}
