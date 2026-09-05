import Foundation
import IbudoCommands
import IbudoCore

public enum CommandPaletteSearchTrigger: String, Sendable {
  case open
  case input
  case sourceRefresh = "source_refresh"
}

public typealias CommandPaletteAsyncSearch =
  @MainActor (RootSearchQuery, CommandPaletteSearchTrigger) async -> [RootSearchSection]

@MainActor
private struct CommandPalettePendingPrimaryActivation {
  var generation: Int
  let searchIdentity: String
  let sessionGeneration: Int
  let context: ActionContextSnapshot?
}

@MainActor
final class CommandPaletteSearchState {
  let searchRowsAsync: CommandPaletteAsyncSearch?
  var task: Task<Void, Never>?
  var generation = 0
  var acceptedGeneration = 0
  fileprivate var pendingPrimaryActivation: CommandPalettePendingPrimaryActivation?

  init(searchRowsAsync: CommandPaletteAsyncSearch?) {
    self.searchRowsAsync = searchRowsAsync
  }

  deinit {
    task?.cancel()
  }
}

extension CommandPaletteController {
  public func refreshResultsIfOpen() {
    guard isOpen else {
      return
    }
    refresh(trigger: .sourceRefresh)
  }

  func validateActionList() {
    guard isActionListOpen else { return }
    guard let selectedRow, let actionListRow,
      selectedRow.id == actionListRow.id,
      selectedRow.kind == actionListRow.kind,
      selectedRow.primaryAction == actionListRow.primaryAction,
      selectedRow.secondaryActions == actionListRow.secondaryActions
    else {
      closeActionList()
      return
    }
  }

  var hasPendingSearch: Bool {
    searchState.task != nil && searchState.acceptedGeneration != searchState.generation
  }

  func refresh(trigger: CommandPaletteSearchTrigger) {
    let query = RootSearchQuery(query)
    guard let searchRowsAsync = searchState.searchRowsAsync,
      !query.rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      cancelPendingSearch()
      searchState.generation += 1
      searchState.acceptedGeneration = searchState.generation
      results = RootSearchResult(sections: searchRows(query))
      return
    }

    let sessionGeneration = paletteSessionGeneration
    let context = openedContext
    let pendingActivation = searchState.pendingPrimaryActivation
    searchState.task?.cancel()
    searchState.generation += 1
    let generation = searchState.generation
    if trigger == .sourceRefresh,
      var pendingActivation,
      pendingActivation.searchIdentity == query.normalized,
      pendingActivation.sessionGeneration == sessionGeneration,
      pendingActivation.context == context
    {
      pendingActivation.generation = generation
      searchState.pendingPrimaryActivation = pendingActivation
    } else {
      searchState.pendingPrimaryActivation = nil
    }
    searchState.task = Task { @MainActor [weak self] in
      let sections = await searchRowsAsync(query, trigger)
      guard let self else {
        return
      }
      defer {
        if searchState.generation == generation {
          searchState.task = nil
        }
      }
      guard !Task.isCancelled,
        isOpen,
        searchState.generation == generation,
        paletteSessionGeneration == sessionGeneration,
        RootSearchQuery(self.query).normalized == query.normalized,
        openedContext == context
      else {
        return
      }

      results = RootSearchResult(sections: sections)
      searchState.acceptedGeneration = generation
      guard searchState.pendingPrimaryActivation?.generation == generation else {
        return
      }
      searchState.pendingPrimaryActivation = nil
      runSelected()
    }
  }

  func cancelPendingSearch() {
    searchState.task?.cancel()
    searchState.task = nil
    searchState.generation += 1
    searchState.acceptedGeneration = searchState.generation
    searchState.pendingPrimaryActivation = nil
  }

  func cancelPendingPrimaryActivation() {
    searchState.pendingPrimaryActivation = nil
  }

  func queuePrimaryActivationForPendingSearch() -> Bool {
    guard hasPendingSearch else {
      return false
    }
    searchState.pendingPrimaryActivation = CommandPalettePendingPrimaryActivation(
      generation: searchState.generation,
      searchIdentity: RootSearchQuery(query).normalized,
      sessionGeneration: paletteSessionGeneration,
      context: openedContext
    )
    return true
  }

  public func runRow(at index: Int, renderedRowID: String) {
    guard !hasPendingSearch,
      flatRows.indices.contains(index),
      flatRows[index].id == renderedRowID
    else {
      return
    }
    moveSelection(index - selectedIndex)
    runSelected()
  }

  func waitForPendingSearchForTesting() async {
    for _ in 0..<100 {
      guard let task = searchState.task else {
        return
      }
      await task.value
    }
  }

  public var flatRows: [RootSearchRow] {
    indexedResults.flatRows
  }

  public var selectedRow: RootSearchRow? {
    renderModel.selectedRow
  }
}
