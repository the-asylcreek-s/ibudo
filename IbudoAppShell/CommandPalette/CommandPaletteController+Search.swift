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
  let scope: String?
  let session: Int
  let context: ActionContextSnapshot?
  let source: AnyHashable?
}

@MainActor
final class CommandPaletteSearchState {
  let searchRowsAsync: CommandPaletteAsyncSearch?
  let sourceIdentity: @MainActor () -> AnyHashable?
  var workspaceIdentity: @MainActor () -> AnyHashable? = { nil }
  var openedWorkspaceIdentity: AnyHashable?
  var workspaceIsCurrent: Bool { workspaceIdentity() == openedWorkspaceIdentity }
  let trace: CommandPaletteSearchTrace
  var task: Task<Void, Never>?
  var generation = 0
  var hasUserSelection = false
  var isSearching = false
  /// Advances on open and on every source refresh, never on typing; row caches key on it.
  var rowsRevision = 0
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
}

extension CommandPaletteController {
  public var capturedWorkspaceIdentity: AnyHashable? { searchState.openedWorkspaceIdentity }
  public var searchSessionID: Int { paletteSessionGeneration }
  public var searchRowsRevision: Int { searchState.rowsRevision }

  public func trackWorkspaceIdentity(_ identity: @escaping @MainActor () -> AnyHashable?) {
    searchState.workspaceIdentity = identity
  }

  public func refreshResultsIfOpen() {
    guard isOpen else { return }
    refresh(trigger: .sourceRefresh)
  }

  /// Refreshes for a source whose change leaves the action rows as they were (a file index tick),
  /// so their cached rows stay valid.
  public func refreshResultsIfOpenKeepingRows() {
    guard isOpen else { return }
    refresh(trigger: .sourceRefresh, invalidatesRows: false)
  }

  /// Refreshes for a source that feeds only rows of `kinds`. A scope that shows none of them,
  /// like Files, would only repeat its own searches (a remote file search is a request to the host).
  public func refreshResultsIfOpen(whenShowing kinds: Set<RootSearchResultKind>) {
    if let shown = activeScope?.kinds, shown.isDisjoint(with: kinds) { return }
    refreshResultsIfOpen()
  }

  public func refreshResultsIfOpen(replacingContext context: ActionContextSnapshot) {
    guard isOpen else {
      return
    }
    let sameFocusTarget =
      openedContext?.focusedWindowID == context.focusedWindowID
      && openedContext?.workspace?.id == context.workspace?.id
      && openedContext?.workspaceTab?.id == context.workspaceTab?.id
      && openedContext?.selectedPane?.id == context.selectedPane?.id
      && openedContext?.selectedPane?.localCWD == context.selectedPane?.localCWD
      && openedContext?.selectedPane?.remoteCWD == context.selectedPane?.remoteCWD
    if !sameFocusTarget, openedContext != context {
      closeActionList()
    }
    openedContext = context
    if sameFocusTarget {
      searchState.identity = currentSearchIdentity
    }
    refresh(trigger: .sourceRefresh)
  }

  /// Swaps in fresher repo state (staged flags, a newly resolved repo) without treating it as a
  /// new search: the query, the user's selection and any open action list are kept.
  public func refreshResultsIfOpen(updatingRepo repo: RepoActionContext?) {
    guard isOpen, var context = openedContext, context.repo != repo else { return }
    context.repo = repo
    openedContext = context
    searchState.identity = currentSearchIdentity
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
      closeActionListRequestingParentSearchFocus()
      return
    }
  }

  var hasPendingSearch: Bool { searchState.task != nil && flatRows.isEmpty }

  private var currentSearchIdentity: CommandPaletteSearchIdentity {
    CommandPaletteSearchIdentity(
      query: RootSearchQuery(query).normalized, scope: stepState.scopeID,
      session: paletteSessionGeneration,
      context: openedContext, source: searchState.sourceIdentity())
  }

  func refresh(trigger: CommandPaletteSearchTrigger, invalidatesRows: Bool = true) {
    guard searchState.workspaceIsCurrent else { return }
    if trigger != .input && invalidatesRows { searchState.rowsRevision += 1 }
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
    searchState.isSearching =
      searchState.searchRowsAsync != nil && !query.normalized.isEmpty && expectsSlowSearchSource()
    let deferEmptyReadyDuringSourceRefresh =
      retaining && query.normalized.isEmpty && searchState.searchRowsAsync != nil && ready.isEmpty
      && !flatRows.isEmpty
    if !deferEmptyReadyDuringSourceRefresh {
      publishSearchSections(
        ready, preservingSelection: retaining,
        pending: searchState.isSearching)
      searchState.trace(trigger, "ready", "published", flatRows.count, searchMilliseconds(start))
    }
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
      var asyncPublished = false
      var latest = ready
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
        asyncPublished = true
        latest = sections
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
      searchState.isSearching = !query.normalized.isEmpty && hasPendingSearchSource()
      if deferEmptyReadyDuringSourceRefresh && !asyncPublished {
        publishSearchSections(ready, preservingSelection: retaining)
      } else if !query.normalized.isEmpty, flatRows.isEmpty,
        results.sections.allSatisfy({ $0.note == nil })
      {
        // A source's own reason for being empty outlives the search; the rest falls back to the scope's.
        publishSearchSections(
          latest.filter { $0.emptyMessage != nil }, preservingSelection: true)
      } else {
        syncRenderModel()
      }
      searchState.pendingPrimaryActivation = false
      searchState.trace(trigger, "complete", "completed", flatRows.count, searchMilliseconds(start))
    }
  }

  private func publishSearchSections(
    _ sourceSections: [RootSearchSection], preservingSelection: Bool, pending: Bool = false
  ) {
    let sections = addingScopeSections(to: sourceSections)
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
    searchState.isSearching = false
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

  /// Runs the row currently shown at `index`; nothing happens when no such row is shown yet.
  public func runRow(at index: Int) {
    guard flatRows.indices.contains(index) else { return }
    runRow(at: index, renderedRowID: flatRows[index].id)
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
