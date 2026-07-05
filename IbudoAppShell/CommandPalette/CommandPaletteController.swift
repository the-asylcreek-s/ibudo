import Foundation
import IbudoCommands
import IbudoCore
import Observation

@MainActor
@Observable
public final class CommandPaletteController {
  public private(set) var isOpen = false
  public var query = ""
  public private(set) var selectedIndex = 0 {
    didSet { syncRenderModel() }
  }
  public private(set) var openedContext: ActionContextSnapshot?
  public private(set) var results = RootSearchResult(sections: []) {
    didSet {
      indexedResults = CommandPaletteIndexedResults(sections: results.sections)
      syncRenderModel()
    }
  }
  public private(set) var feedback: String? {
    didSet { syncRenderModel() }
  }
  public private(set) var isActionListOpen = false
  public private(set) var actionListRow: RootSearchRow?
  public var actionListQuery = ""
  public private(set) var actionListSelectedIndex = 0
  public private(set) var actionListActions: [RootSearchAction] = []
  public private(set) var parentSearchFocusRequestToken = 0
  public private(set) var renderModel = CommandPaletteRenderModel(
    indexedResults: CommandPaletteIndexedResults(sections: []),
    selectedIndex: 0,
    feedback: nil
  )

  @ObservationIgnored private let searchRows: @MainActor (RootSearchQuery) -> [RootSearchSection]
  @ObservationIgnored private let dispatch:
    @MainActor (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) ->
      ActionDispatchResult
  @ObservationIgnored private let needsDispatchContextPreflight:
    @MainActor (ActionRequest, ActionContextSnapshot) -> Bool
  @ObservationIgnored private let dispatchContextPreflight:
    @MainActor (ActionRequest, ActionContextSnapshot) async -> ActionContextSnapshot
  @ObservationIgnored private let confirmAction:
    @MainActor (ActionConfirmationPrompt, ActionRequest, ActionContextSnapshot) -> Bool
  @ObservationIgnored private let restoreFocus: @MainActor (ActionContextSnapshot) -> Void
  @ObservationIgnored private let recordUsage: @MainActor (ActionID) -> Void
  @ObservationIgnored private var indexedResults = CommandPaletteIndexedResults(sections: [])

  public init(
    searchRows: @escaping @MainActor (RootSearchQuery) -> [RootSearchSection],
    dispatch: @escaping @MainActor (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult,
    needsDispatchContextPreflight:
      @escaping @MainActor (ActionRequest, ActionContextSnapshot) -> Bool = { _, _ in false },
    dispatchContextPreflight:
      @escaping @MainActor (ActionRequest, ActionContextSnapshot) async -> ActionContextSnapshot = {
        _, context in context
      },
    restoreFocus: @escaping @MainActor (ActionContextSnapshot) -> Void = { _ in },
    recordUsage: @escaping @MainActor (ActionID) -> Void
  ) {
    self.searchRows = searchRows
    self.dispatch = { request, context, _ in
      dispatch(request, context)
    }
    self.needsDispatchContextPreflight = needsDispatchContextPreflight
    self.dispatchContextPreflight = dispatchContextPreflight
    self.confirmAction = { _, _, _ in false }
    self.restoreFocus = restoreFocus
    self.recordUsage = recordUsage
  }

  public init(
    searchRows: @escaping @MainActor (RootSearchQuery) -> [RootSearchSection],
    dispatchWithConfirmation:
      @escaping @MainActor (
        ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation
      ) -> ActionDispatchResult,
    needsDispatchContextPreflight:
      @escaping @MainActor (ActionRequest, ActionContextSnapshot) -> Bool = { _, _ in false },
    dispatchContextPreflight:
      @escaping @MainActor (ActionRequest, ActionContextSnapshot) async -> ActionContextSnapshot = {
        _, context in context
      },
    confirmAction:
      @escaping @MainActor (
        ActionConfirmationPrompt, ActionRequest, ActionContextSnapshot
      ) -> Bool = { _, _, _ in false },
    restoreFocus: @escaping @MainActor (ActionContextSnapshot) -> Void = { _ in },
    recordUsage: @escaping @MainActor (ActionID) -> Void
  ) {
    self.searchRows = searchRows
    self.dispatch = dispatchWithConfirmation
    self.needsDispatchContextPreflight = needsDispatchContextPreflight
    self.dispatchContextPreflight = dispatchContextPreflight
    self.confirmAction = confirmAction
    self.restoreFocus = restoreFocus
    self.recordUsage = recordUsage
  }

  public func open(context: ActionContextSnapshot) {
    guard !(isOpen && isActionListOpen) else {
      return
    }
    closeActionList()
    openedContext = context
    isOpen = true
    query = ""
    selectedIndex = 0
    feedback = nil
    refresh()
  }

  public func close() {
    close(restoringFocus: true)
  }

  private func close(restoringFocus: Bool) {
    let context = openedContext
    closeActionList()
    isOpen = false
    query = ""
    selectedIndex = 0
    openedContext = nil
    results = RootSearchResult(sections: [])
    feedback = nil
    if restoringFocus, let context {
      restoreFocus(context)
    }
  }

  public func refreshResultsIfOpen() {
    guard isOpen else {
      return
    }
    closeActionList()
    refresh()
  }

  public func refreshResultsIfOpen(replacingContext context: ActionContextSnapshot) {
    guard isOpen else {
      return
    }
    openedContext = context
    closeActionList()
    refresh()
  }

  public func updateQuery(_ value: String) {
    query = value
    selectedIndex = 0
    feedback = nil
    closeActionList()
    refresh()
  }

  public func moveSelection(_ delta: Int) {
    guard !isActionListOpen else {
      return
    }
    let rows = flatRows
    guard !rows.isEmpty else {
      selectedIndex = 0
      return
    }
    let nextIndex = max(0, min(rows.count - 1, selectedIndex + delta))
    guard nextIndex != selectedIndex else {
      return
    }
    selectedIndex = nextIndex
    closeActionList()
  }

  public func runSelected() {
    guard !isActionListOpen else {
      return
    }
    guard let context = openedContext else {
      return
    }
    guard let action = selectedRow?.primaryAction else {
      return
    }

    dispatchAction(action, context: context)
  }

  public func runActionListSelected() {
    guard let context = openedContext else {
      return
    }
    let rows = filteredActionListRows
    guard rows.indices.contains(actionListSelectedIndex) else {
      return
    }

    dispatchAction(rows[actionListSelectedIndex].action, context: context)
  }

  private func dispatchAction(_ action: RootSearchAction, context: ActionContextSnapshot) {
    guard let actionID = action.actionID else {
      return
    }
    let preservedQuery = query
    let preservedSelectedIndex = selectedIndex
    let preservedResults = results
    let request = ActionRequest(
      id: actionID,
      payload: action.payload ?? [:]
    )
    close(restoringFocus: false)

    guard needsDispatchContextPreflight(request, context) else {
      dispatchAction(
        request,
        context: context,
        preservedQuery: preservedQuery,
        preservedSelectedIndex: preservedSelectedIndex,
        preservedResults: preservedResults
      )
      return
    }

    Task { @MainActor [weak self] in
      guard let self else {
        return
      }
      let context = await dispatchContextPreflight(request, context)
      dispatchAction(
        request,
        context: context,
        preservedQuery: preservedQuery,
        preservedSelectedIndex: preservedSelectedIndex,
        preservedResults: preservedResults
      )
    }
  }

  private func dispatchAction(
    _ request: ActionRequest,
    context: ActionContextSnapshot,
    preservedQuery: String,
    preservedSelectedIndex: Int,
    preservedResults: RootSearchResult
  ) {
    switch dispatch(request, context, .none) {
    case .succeeded(let receipt):
      recordUsage(receipt.actionID)
      restoreFocus(context)
    case .unavailable(let unavailable):
      restoreOpenState(
        context: context,
        query: preservedQuery,
        selectedIndex: preservedSelectedIndex,
        results: preservedResults)
      feedback = unavailable.reason
    case .requiresConfirmation(let prompt):
      guard confirmAction(prompt, request, context) else {
        restoreFocus(context)
        return
      }
      switch dispatch(request, context, .confirmed(prompt.id)) {
      case .succeeded(let receipt):
        recordUsage(receipt.actionID)
        restoreFocus(context)
      case .failed, .unavailable, .requiresConfirmation:
        restoreFocus(context)
      }
    case .failed(let failure):
      restoreOpenState(
        context: context,
        query: preservedQuery,
        selectedIndex: preservedSelectedIndex,
        results: preservedResults)
      feedback = failure.message
    }
  }

  public func openActionList() {
    guard !isActionListOpen else {
      return
    }

    guard let selectedRow else {
      closeActionList()
      showUnavailableFeedback()
      return
    }

    let secondaryActions = Self.executableSecondaryActions(for: selectedRow)
    let actions = Self.executableActions(for: selectedRow)
    guard !secondaryActions.isEmpty, !actions.isEmpty else {
      closeActionList()
      showUnavailableFeedback()
      return
    }

    actionListRow = selectedRow
    actionListActions = actions
    actionListQuery = ""
    actionListSelectedIndex = 0
    isActionListOpen = true
    feedback = nil
  }

  public func closeActionList() {
    isActionListOpen = false
    actionListRow = nil
    actionListQuery = ""
    actionListSelectedIndex = 0
    actionListActions = []
  }

  public func dismissActionListFromOverlay() {
    closeActionListRequestingParentSearchFocus()
  }

  public func closeActionListRequestingParentSearchFocus() {
    let shouldRequestFocus = isOpen && isActionListOpen
    closeActionList()
    if shouldRequestFocus {
      parentSearchFocusRequestToken += 1
    }
  }

  public func updateActionListQuery(_ value: String) {
    actionListQuery = value
    actionListSelectedIndex = 0
  }

  public func moveActionListSelection(_ delta: Int) {
    let rows = filteredActionListRows
    guard !rows.isEmpty else {
      actionListSelectedIndex = 0
      return
    }
    let nextIndex = max(0, min(rows.count - 1, actionListSelectedIndex + delta))
    guard nextIndex != actionListSelectedIndex else {
      return
    }
    actionListSelectedIndex = nextIndex
  }

  public func selectActionListRow(_ index: Int) {
    guard filteredActionListRows.indices.contains(index) else {
      return
    }
    actionListSelectedIndex = index
  }

  public var actionListRenderModel: CommandPaletteActionListRenderModel? {
    guard isActionListOpen, let actionListRow else {
      return nil
    }
    return CommandPaletteActionListRenderModel(
      capturedRow: actionListRow,
      actions: actionListActions,
      query: actionListQuery,
      selectedIndex: actionListSelectedIndex
    )
  }

  public var flatRows: [RootSearchRow] {
    indexedResults.flatRows
  }

  public var selectedRow: RootSearchRow? {
    renderModel.selectedRow
  }

  private func refresh() {
    results = RootSearchResult(sections: searchRows(RootSearchQuery(query)))
  }

  private static func executableActions(for row: RootSearchRow) -> [RootSearchAction] {
    ([row.primaryAction] + row.secondaryActions).filter { action in
      action.enabled && action.actionID != nil
    }
  }

  private static func executableSecondaryActions(for row: RootSearchRow) -> [RootSearchAction] {
    row.secondaryActions.filter { action in
      action.enabled && action.actionID != nil
    }
  }

  private var filteredActionListRows: [(index: Int, action: RootSearchAction)] {
    let normalizedQuery = actionListQuery.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    return actionListActions.enumerated().compactMap { index, action in
      guard normalizedQuery.isEmpty || action.title.lowercased().contains(normalizedQuery) else {
        return nil
      }
      return (index, action)
    }
  }

  private func showUnavailableFeedback() {
    feedback = "Actions are not available yet."
  }

  private func restoreOpenState(
    context: ActionContextSnapshot,
    query: String,
    selectedIndex: Int,
    results: RootSearchResult
  ) {
    openedContext = context
    isOpen = true
    self.query = query
    self.selectedIndex = selectedIndex
    self.results = results
  }

  private func syncRenderModel() {
    renderModel = CommandPaletteRenderModel(
      indexedResults: indexedResults,
      selectedIndex: selectedIndex,
      feedback: feedback
    )
  }
}
