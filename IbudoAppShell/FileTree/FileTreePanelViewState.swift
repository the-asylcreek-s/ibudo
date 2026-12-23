import Foundation
import IbudoCommands
import IbudoCore

public enum FileTreePanelKeyboardIntent: Equatable, Sendable {
  case moveUp
  case moveDown
  case collapseLeft
  case expandRight
  case primaryAction
  case refresh
}

public enum FileTreePanelLocalIntent: Equatable, Sendable {
  case none
  case selected(FileTreeEntryID)
  case expanded(FileTreeEntryID)
  case collapsed(FileTreeEntryID)
  case dispatch(ActionRequest)

  public var actionRequest: ActionRequest? {
    if case .dispatch(let request) = self {
      return request
    }
    return nil
  }
}

public struct FileTreePanelViewState: Equatable, Sendable {
  public var selectedEntryID: FileTreeEntryID?
  public var selectedSearchResultID: FileSearchRecordID?
  public var expandedEntryIDs: Set<FileTreeEntryID>
  public var lastLocalIntent: FileTreePanelLocalIntent
  public var searchQuery: String
  /// The panel comes and goes and tabs share this state, so an old request must not replay.
  private var handledRevealAt: ContinuousClock.Instant?
  /// The row the tree still has to scroll to, for a reveal or a keyboard move.
  var pendingReveal: FileTreeRevealRequest?

  public init(
    selectedEntryID: FileTreeEntryID? = nil,
    selectedSearchResultID: FileSearchRecordID? = nil,
    expandedEntryIDs: Set<FileTreeEntryID> = [],
    lastLocalIntent: FileTreePanelLocalIntent = .none,
    searchQuery: String = ""
  ) {
    self.selectedEntryID = selectedEntryID
    self.selectedSearchResultID = selectedSearchResultID
    self.expandedEntryIDs = expandedEntryIDs
    self.lastLocalIntent = lastLocalIntent
    self.searchQuery = searchQuery
  }

  public var hasActiveSearch: Bool {
    !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// A search hides the tree, so a new reveal clears it.
  mutating func handleReveal(_ request: FileTreeRevealRequest) {
    if let handledRevealAt, request.requestedAt <= handledRevealAt { return }
    handledRevealAt = request.requestedAt
    searchQuery = ""
    pendingReveal = request
  }

  public func searchQueryRequest(model: FileTreePanelModel) -> FileSearchQuery {
    FileSearchQuery(
      rawText: searchQuery,
      includeHidden: model.state.filters.showHiddenDotfiles,
      includeStaticNoise: model.state.filters.showStaticNoise
    )
  }

  @discardableResult
  public mutating func reconcileSearchSelection(
    model: FileTreePanelModel
  ) -> FileSearchRecordID? {
    guard hasActiveSearch else {
      selectedSearchResultID = nil
      return nil
    }
    let rows = model.visibleSearchRows(for: self)
    guard !rows.isEmpty else {
      selectedSearchResultID = nil
      return nil
    }
    if let selectedSearchResultID, rows.contains(where: { $0.id == selectedSearchResultID }) {
      return selectedSearchResultID
    }
    selectedSearchResultID = rows[0].id
    return selectedSearchResultID
  }

  @discardableResult
  public mutating func moveSearchSelection(
    by offset: Int,
    model: FileTreePanelModel
  ) -> FileSearchRecordID? {
    let rows = model.visibleSearchRows(for: self)
    guard !rows.isEmpty else {
      selectedSearchResultID = nil
      return nil
    }
    let currentIndex = selectedSearchResultID.flatMap { selectedID in
      rows.firstIndex { $0.id == selectedID }
    }
    let nextIndex: Int
    if let currentIndex {
      nextIndex = min(max(currentIndex + offset, 0), rows.count - 1)
    } else {
      nextIndex = offset < 0 ? rows.count - 1 : 0
    }
    selectedSearchResultID = rows[nextIndex].id
    return selectedSearchResultID
  }

  @discardableResult
  public mutating func selectSearchResult(
    _ rowID: FileSearchRecordID,
    model: FileTreePanelModel
  ) -> FileSearchRecordID? {
    guard model.visibleSearchRows(for: self).contains(where: { $0.id == rowID }) else {
      return nil
    }
    selectedSearchResultID = rowID
    return rowID
  }

  public func selectedSearchResultPrimaryAction(
    model: FileTreePanelModel
  ) -> ActionRequest? {
    guard
      let selectedSearchResultID,
      let row = model.visibleSearchRows(for: self).first(where: {
        $0.id == selectedSearchResultID
      })
    else {
      return nil
    }
    return model.primaryOpenRequest(for: row)
  }

  @discardableResult
  public mutating func select(
    rowID: FileTreeEntryID,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    guard model.row(id: rowID) != nil else {
      lastLocalIntent = .none
      return .none
    }
    selectedEntryID = rowID
    lastLocalIntent = .selected(rowID)
    return lastLocalIntent
  }

  @discardableResult
  public mutating func toggleExpansion(
    rowID: FileTreeEntryID,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    guard let row = model.row(id: rowID), row.isContainer else {
      lastLocalIntent = .none
      return .none
    }
    lastLocalIntent = .dispatch(model.openPreviewRequest(for: row))
    return lastLocalIntent
  }

  @discardableResult
  public mutating func handle(
    _ intent: FileTreePanelKeyboardIntent,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    selectedEntryID = model.selectedEntryID
    switch intent {
    case .moveUp:
      return moveSelection(offset: -1, model: model)
    case .moveDown:
      return moveSelection(offset: 1, model: model)
    case .collapseLeft:
      guard
        let selectedEntryID,
        let row = model.row(id: selectedEntryID)
      else {
        lastLocalIntent = .none
        return .none
      }
      if row.isContainer, model.state.expandedEntryIDs.contains(selectedEntryID) {
        lastLocalIntent = .dispatch(model.openPreviewRequest(for: row))
        return lastLocalIntent
      }
      return selectParent(of: row, model: model)
    case .expandRight:
      guard let selectedEntryID, let row = model.row(id: selectedEntryID), row.isContainer else {
        lastLocalIntent = .none
        return .none
      }
      guard !model.state.expandedEntryIDs.contains(selectedEntryID) else {
        lastLocalIntent = .none
        return .none
      }
      lastLocalIntent = .dispatch(model.openPreviewRequest(for: row))
      return lastLocalIntent
    case .primaryAction:
      guard let selectedEntryID else {
        lastLocalIntent = .none
        return .none
      }
      return primaryAction(rowID: selectedEntryID, model: model)
    case .refresh:
      lastLocalIntent = .dispatch(model.refreshRequest())
      return lastLocalIntent
    }
  }

  @discardableResult
  public mutating func performKeyboardIntent(
    _ intent: FileTreePanelKeyboardIntent,
    model: FileTreePanelModel,
    dispatch: (ActionRequest) -> ActionDispatchResult,
    selectEntry: (FileTreeEntryID?) -> Void
  ) -> FileTreePanelLocalIntent {
    let localIntent = handle(intent, model: model)
    switch localIntent {
    case .selected(let entryID):
      selectEntry(entryID)
      pendingReveal = FileTreeRevealRequest(entryID: entryID)
    case .dispatch(let request):
      _ = dispatch(request)
    case .none, .expanded, .collapsed:
      break
    }
    return localIntent
  }

  @discardableResult
  public mutating func primaryAction(
    rowID: FileTreeEntryID,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    guard let row = model.row(id: rowID) else {
      lastLocalIntent = .none
      return .none
    }
    if row.isContainer {
      return toggleExpansion(rowID: rowID, model: model)
    }
    guard model.allowsPreview else { return select(rowID: rowID, model: model) }
    lastLocalIntent = .dispatch(model.openPreviewRequest(for: row))
    return lastLocalIntent
  }

  private mutating func moveSelection(
    offset: Int,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    guard !model.visibleRows.isEmpty else {
      lastLocalIntent = .none
      return .none
    }
    let currentIndex = selectedEntryID.flatMap { selectedID in
      model.visibleRows.firstIndex { $0.id == selectedID }
    }
    let nextIndex: Int
    if let currentIndex {
      nextIndex = min(max(currentIndex + offset, 0), model.visibleRows.count - 1)
    } else {
      nextIndex = offset < 0 ? model.visibleRows.count - 1 : 0
    }
    let nextID = model.visibleRows[nextIndex].id
    selectedEntryID = nextID
    lastLocalIntent = .selected(nextID)
    return lastLocalIntent
  }

  private mutating func selectParent(
    of row: FileTreePanelRow,
    model: FileTreePanelModel
  ) -> FileTreePanelLocalIntent {
    guard
      let currentIndex = model.visibleRows.firstIndex(where: { $0.id == row.id }),
      let parent = model.visibleRows[..<currentIndex].last(where: { $0.depth < row.depth })
    else {
      lastLocalIntent = .none
      return .none
    }
    selectedEntryID = parent.id
    lastLocalIntent = .selected(parent.id)
    return lastLocalIntent
  }
}
