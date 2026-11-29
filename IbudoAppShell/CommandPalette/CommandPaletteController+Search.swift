import Foundation
import IbudoCommands
import IbudoCore

public enum CommandPaletteSearchTrigger: String, Sendable {
  case open
  case input
  case sourceRefresh = "source_refresh"
}

/// Replaces the complete current-query snapshot. A failed source must not publish an empty success.
public typealias CommandPaletteSearchPublication =
  @MainActor ([RootSearchSection], String) -> Bool

public typealias CommandPaletteAsyncSearch =
  @MainActor (
    RootSearchQuery, CommandPaletteSearchTrigger,
    @escaping CommandPaletteSearchPublication
  ) async -> Void

public typealias CommandPaletteSearchTrace =
  @MainActor (CommandPaletteSearchTrigger, String, String, Int, Double) -> Void

private struct CommandPaletteSearchIdentity: Equatable {
  let query: String
  let session: Int
  let context: ActionContextSnapshot?
  let source: AnyHashable?
}

@MainActor
final class CommandPaletteSearchState {
  let searchRowsAsync: CommandPaletteAsyncSearch?
  let sourceIdentity: @MainActor () -> AnyHashable?
  var workspaceIdentity: @MainActor (ActionContextSnapshot) -> AnyHashable? = { _ in nil }
  // Async dispatch still needs the opening window after the palette closes.
  private(set) var openedWorkspaceContext: ActionContextSnapshot?
  private(set) var openedWorkspaceIdentity: AnyHashable?
  var workspaceIsCurrent: Bool {
    guard let openedWorkspaceContext else { return false }
    return workspaceIdentity(openedWorkspaceContext) == openedWorkspaceIdentity
  }
  let trace: CommandPaletteSearchTrace
  var task: Task<Void, Never>?
  var generation = 0
  var hasUserSelection = false
  fileprivate var identity: CommandPaletteSearchIdentity?
  fileprivate var pendingPrimaryActivation = false

  init(
    searchRowsAsync: CommandPaletteAsyncSearch?,
    sourceIdentity: @escaping @MainActor () -> AnyHashable?,
    trace: @escaping CommandPaletteSearchTrace
  ) {
    self.searchRowsAsync = searchRowsAsync
    self.sourceIdentity = sourceIdentity
    self.trace = trace
  }

  deinit { task?.cancel() }

  func captureWorkspace(for context: ActionContextSnapshot) {
    openedWorkspaceContext = context
    openedWorkspaceIdentity = workspaceIdentity(context)
  }
}

extension CommandPaletteController {
  public var capturedWorkspaceContext: ActionContextSnapshot? { searchState.openedWorkspaceContext }
  public var capturedWorkspaceIdentity: AnyHashable? { searchState.openedWorkspaceIdentity }
  public var searchSessionID: Int { paletteSessionGeneration }

  public func trackWorkspaceIdentity(
    _ identity: @escaping @MainActor (ActionContextSnapshot) -> AnyHashable?
  ) {
    searchState.workspaceIdentity = identity
  }

  public func refreshResultsIfOpen() {
    guard isOpen else { return }
    refresh(trigger: .sourceRefresh)
  }

  public func refreshResultsIfOpen(replacingContext context: ActionContextSnapshot) {
    guard isOpen, searchState.workspaceIdentity(context) == searchState.openedWorkspaceIdentity else {
      return
    }
    if openedContext != context {
      closeActionList()
    }
    openedContext = context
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

  var hasPendingSearch: Bool { searchState.task != nil && flatRows.isEmpty }

  private var currentSearchIdentity: CommandPaletteSearchIdentity {
    CommandPaletteSearchIdentity(
      query: RootSearchQuery(query).normalized, session: paletteSessionGeneration,
      context: openedContext, source: searchState.sourceIdentity())
  }

  func refresh(trigger: CommandPaletteSearchTrigger) {
    guard searchState.workspaceIsCurrent else { return }
    let query = RootSearchQuery(query)
    let identity = currentSearchIdentity
    let retaining = trigger == .sourceRefresh && searchState.identity == identity
    searchState.task?.cancel()
    searchState.generation += 1
    let generation = searchState.generation
    if !retaining {
      searchState.pendingPrimaryActivation = false
      searchState.hasUserSelection = false
    }
    searchState.identity = identity
    let clock = ContinuousClock()
    let start = clock.now
    // The provider includes retained enrichment; the controller never merges prior-query rows.
    let ready = searchRows(query)
    publishSearchSections(
      ready, preservingSelection: retaining,
      pending: searchState.searchRowsAsync != nil && !query.normalized.isEmpty)
    searchState.trace(trigger, "ready", "published", flatRows.count, searchMilliseconds(start))
    if searchState.pendingPrimaryActivation, selectedRow != nil {
      searchState.pendingPrimaryActivation = false
      runSelected()
      guard isOpen, searchState.generation == generation, currentSearchIdentity == identity else {
        return
      }
    }
    guard let searchRowsAsync = searchState.searchRowsAsync else {
      searchState.task = nil
      return
    }
    searchState.task = Task { @MainActor [weak self] in
      guard !Task.isCancelled, self?.searchState.workspaceIsCurrent == true else { return }
      await searchRowsAsync(query, trigger) { [weak self] sections, phase in
        guard let self else { return false }
        guard !Task.isCancelled, isOpen, searchState.generation == generation,
          currentSearchIdentity == identity
        else {
          searchState.trace(
            trigger, phase, "discarded", sections.flatMap(\.rows).count,
            searchMilliseconds(start))
          return false
        }
        publishSearchSections(
          sections, preservingSelection: true, pending: !query.normalized.isEmpty)
        searchState.trace(trigger, phase, "published", flatRows.count, searchMilliseconds(start))
        if searchState.pendingPrimaryActivation, selectedRow != nil {
          searchState.pendingPrimaryActivation = false
          runSelected()
        }
        return true
      }
      guard let self, searchState.generation == generation else { return }
      searchState.task = nil
      if !query.normalized.isEmpty, flatRows.isEmpty,
        results.sections.allSatisfy({ $0.note == nil })
      {
        publishSearchSections([], preservingSelection: true)
      }
      searchState.pendingPrimaryActivation = false
      searchState.trace(trigger, "complete", "completed", flatRows.count, searchMilliseconds(start))
    }
  }

  private func publishSearchSections(
    _ sections: [RootSearchSection], preservingSelection: Bool, pending: Bool = false
  ) {
    let previousID = preservingSelection && searchState.hasUserSelection ? selectedRow?.id : nil
    let rows = sections.flatMap(\.rows)
    // Set the new index before results validates the captured action list.
    let retainedIndex = previousID.flatMap { id in rows.firstIndex { $0.id == id } }
    if previousID != nil && retainedIndex == nil { searchState.hasUserSelection = false }
    selectedIndex = retainedIndex ?? 0
    results = RootSearchResult(
      sections: pending && sections.isEmpty
        ? [RootSearchSection(title: "Results", rows: [])] : sections)
  }

  private func searchMilliseconds(_ start: ContinuousClock.Instant) -> Double {
    let duration = start.duration(to: ContinuousClock().now).components
    return Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15
  }

  func resumeSearchAfterFailedDispatch() {
    guard searchState.searchRowsAsync != nil else { return }
    searchState.identity = currentSearchIdentity
    searchState.hasUserSelection = true
    refresh(trigger: .sourceRefresh)
  }

  func pinSearchSelection() {
    if selectedRow != nil { searchState.hasUserSelection = true }
  }

  func cancelPendingSearch() {
    searchState.task?.cancel()
    searchState.task = nil
    searchState.generation += 1
    searchState.identity = nil
    searchState.hasUserSelection = false
    searchState.pendingPrimaryActivation = false
  }

  func cancelPendingPrimaryActivation() { searchState.pendingPrimaryActivation = false }

  func queuePrimaryActivationForPendingSearch() -> Bool {
    guard hasPendingSearch else { return false }
    searchState.pendingPrimaryActivation = true
    return true
  }

  public func runRow(at index: Int, renderedRowID: String) {
    guard flatRows.indices.contains(index), flatRows[index].id == renderedRowID else { return }
    moveSelection(index - selectedIndex)
    runSelected()
  }

  func waitForPendingSearchForTesting() async {
    for _ in 0..<100 {
      guard let task = searchState.task else { return }
      await task.value
    }
  }

  public var flatRows: [RootSearchRow] { indexedResults.flatRows }
  public var selectedRow: RootSearchRow? { renderModel.selectedRow }
}
