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
  public private(set) var renderModel = CommandPaletteRenderModel(
    indexedResults: CommandPaletteIndexedResults(sections: []),
    selectedIndex: 0,
    feedback: nil
  )

  @ObservationIgnored private let searchRows: @MainActor (RootSearchQuery) -> [RootSearchSection]
  @ObservationIgnored private let dispatch:
    @MainActor (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  @ObservationIgnored private let recordUsage: @MainActor (ActionID) -> Void
  @ObservationIgnored private var indexedResults = CommandPaletteIndexedResults(sections: [])

  public init(
    searchRows: @escaping @MainActor (RootSearchQuery) -> [RootSearchSection],
    dispatch: @escaping @MainActor (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult,
    recordUsage: @escaping @MainActor (ActionID) -> Void
  ) {
    self.searchRows = searchRows
    self.dispatch = dispatch
    self.recordUsage = recordUsage
  }

  public func open(context: ActionContextSnapshot) {
    openedContext = context
    isOpen = true
    query = ""
    selectedIndex = 0
    feedback = nil
    refresh()
  }

  public func close() {
    isOpen = false
    query = ""
    selectedIndex = 0
    openedContext = nil
    results = RootSearchResult(sections: [])
    feedback = nil
  }

  public func refreshResultsIfOpen() {
    guard isOpen else {
      return
    }
    refresh()
  }

  public func updateQuery(_ value: String) {
    query = value
    selectedIndex = 0
    feedback = nil
    refresh()
  }

  public func moveSelection(_ delta: Int) {
    let rows = flatRows
    guard !rows.isEmpty else {
      selectedIndex = 0
      return
    }
    selectedIndex = max(0, min(rows.count - 1, selectedIndex + delta))
  }

  public func runSelected() {
    guard let context = openedContext else {
      return
    }
    guard let actionID = selectedRow?.primaryAction.actionID else {
      return
    }

    let preservedQuery = query
    let preservedSelectedIndex = selectedIndex
    let preservedResults = results
    let request = ActionRequest(
      id: actionID,
      payload: selectedRow?.primaryAction.payload ?? [:]
    )
    close()

    switch dispatch(request, context) {
    case .succeeded(let receipt):
      recordUsage(receipt.actionID)
    case .unavailable(let unavailable):
      restoreOpenState(
        context: context,
        query: preservedQuery,
        selectedIndex: preservedSelectedIndex,
        results: preservedResults)
      feedback = unavailable.reason
    case .requiresConfirmation:
      restoreOpenState(
        context: context,
        query: preservedQuery,
        selectedIndex: preservedSelectedIndex,
        results: preservedResults)
      feedback = "Confirmation is not available yet."
    case .failed(let failure):
      restoreOpenState(
        context: context,
        query: preservedQuery,
        selectedIndex: preservedSelectedIndex,
        results: preservedResults)
      feedback = failure.message
    }
  }

  public func showActionPanelUnavailable() {
    feedback = "Actions are not available yet."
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
