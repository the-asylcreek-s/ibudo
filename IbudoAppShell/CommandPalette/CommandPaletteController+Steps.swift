import Foundation
import IbudoCommands

/// Scope steps: entering a scope narrows the list to one row source, and backing out restores the root list.
extension CommandPaletteController {
  public var activeScope: PaletteScope? { stepState.scope }

  /// Scope rows appear at the top of the root list; inside a scope an empty list says why.
  func addingScopeSections(to sections: [RootSearchSection]) -> [RootSearchSection] {
    if let scope = stepState.scope {
      guard sections.allSatisfy({ $0.rows.isEmpty }) else { return sections }
      return sections + [
        RootSearchSection(
          title: scope.title, rows: [],
          emptyMessage: scope.emptyMessage(scopeFacts(), query: RootSearchQuery(query)))
      ]
    }
    let rows = PaletteScopes.rows(matching: RootSearchQuery(query), facts: scopeFacts())
    return rows.isEmpty ? sections : [RootSearchSection(title: "Scopes", rows: rows)] + sections
  }

  /// Runs the highlighted scope row; false when another kind of row is highlighted.
  func enterSelectedScope() -> Bool {
    guard let row = selectedRow, row.kind == .scope,
      let scope = row.primaryAction.actionID.flatMap(PaletteScopes.scope(actionID:))
    else { return false }
    stepState.enter(scope, from: query)
    restartSearch(query: "")
    return true
  }

  private func leaveScope() {
    restartSearch(query: stepState.back())
  }

  private func restartSearch(query value: String) {
    closeActionList()
    cancelPendingPrimaryActivation()
    query = value
    selectedIndex = 0
    feedback = nil
    parentSearchFocusRequestToken += 1
    refresh(trigger: .input)
  }

  /// Esc backs out of a scope entered from the list; otherwise it closes the palette.
  public func escape() {
    if stepState.escapeBacksOut { leaveScope() } else { close() }
  }

  /// Tab enters the highlighted scope; any other row ignores it.
  public func tab() {
    _ = enterSelectedScope()
  }

  /// Backspace in an empty field leaves a scope; true when the key was used.
  public func backspaceOnEmptyQuery() -> Bool {
    guard stepState.scopeID != nil, query.isEmpty else { return false }
    leaveScope()
    return true
  }
}
