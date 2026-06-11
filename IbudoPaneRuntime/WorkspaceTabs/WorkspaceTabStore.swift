import Foundation
import IbudoCore

@MainActor
public final class WorkspaceTabStore {
  public private(set) var tabs: [WorkspaceTabRecord]
  public private(set) var selectedTabID: WorkspaceTabID
  private weak var lifecycleRecorder: WorkspaceTabLifecycleRecording?
  private var nextPaneSlotIndex: Int
  private var nextPaneContentIndex: Int

  private var idGenerator: WorkspaceTabIDGenerator

  public var selectedTab: WorkspaceTabRecord? {
    tabs.first { $0.id == selectedTabID }
  }

  public init(
    idGenerator: WorkspaceTabIDGenerator = .uuid(),
    now: Date = Date(),
    lifecycleRecorder: WorkspaceTabLifecycleRecording? = nil
  ) {
    var generator = idGenerator
    let tab = Self.makeTab(
      id: generator.nextID(),
      displayIndex: 1,
      paneID: PaneContentID("pane-1"),
      slotID: PaneSlotID("slot-1"),
      now: now
    )
    self.idGenerator = generator
    self.nextPaneSlotIndex = 2
    self.nextPaneContentIndex = 2
    self.lifecycleRecorder = lifecycleRecorder
    self.tabs = [tab]
    self.selectedTabID = tab.id
  }

  public func createTab(now: Date = Date()) -> WorkspaceTabCreateResult {
    let displayIndex = tabs.count + 1
    let paneSlotIndex = nextPaneSlotIndex
    nextPaneSlotIndex += 1
    nextPaneContentIndex = max(nextPaneContentIndex, paneSlotIndex + 1)
    let tab = Self.makeTab(
      id: idGenerator.nextID(),
      displayIndex: displayIndex,
      paneID: PaneContentID("pane-\(paneSlotIndex)"),
      slotID: PaneSlotID("slot-\(paneSlotIndex)"),
      now: now
    )
    tabs.append(tab)
    reindexTabs()
    selectedTabID = tab.id
    lifecycleRecorder?.recordCreate(tabID: tab.id)
    return .created(tab.id)
  }

  @discardableResult
  public func selectTab(_ id: WorkspaceTabID) -> WorkspaceTabSelectResult {
    guard tabs.contains(where: { $0.id == id }) else {
      return .notFound(id)
    }

    selectedTabID = id
    lifecycleRecorder?.recordSelect(tabID: id)
    return .selected(id)
  }

  @discardableResult
  public func renameTab(
    _ id: WorkspaceTabID,
    title: String,
    now: Date = Date()
  ) -> WorkspaceTabRenameResult {
    let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedTitle.isEmpty else {
      return .invalidTitle
    }

    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return .notFound(id)
    }

    tabs[index].userTitleOverride = trimmedTitle
    tabs[index].updatedAt = now
    lifecycleRecorder?.recordRename(tabID: id)
    return .renamed(id)
  }

  @discardableResult
  public func closeTab(_ id: WorkspaceTabID, now: Date = Date()) -> WorkspaceTabCloseResult {
    guard tabs.count > 1 else {
      return .lastTabRejected
    }

    guard let closingIndex = tabs.firstIndex(where: { $0.id == id }) else {
      return .notFound(id)
    }

    let closingID = id
    let closingSelectedTab = selectedTabID == id
    tabs.remove(at: closingIndex)
    reindexTabs(updatedAt: now)

    if closingSelectedTab {
      selectedTabID = tabs[max(closingIndex - 1, 0)].id
    }

    lifecycleRecorder?.recordClose(tabID: closingID)
    return .closed(selectedTabID: selectedTabID)
  }

  public func updateSidebarMode(
    _ mode: PanelModeID,
    for id: WorkspaceTabID,
    now: Date = Date()
  ) {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else {
      return
    }

    tabs[index].sidebarState.activeMode = mode
    tabs[index].updatedAt = now
  }

  public func reservePlaceholderPaneIdentity(
    for tabID: WorkspaceTabID? = nil
  ) -> ReservedPanePlaceholder {
    let paneDisplayIndex = nextPaneDisplayIndex(for: tabID ?? selectedTabID)
    let slotID = PaneSlotID("slot-\(nextPaneSlotIndex)")
    let paneContentID = PaneContentID("pane-\(nextPaneContentIndex)")
    nextPaneSlotIndex += 1
    nextPaneContentIndex += 1

    return ReservedPanePlaceholder(
      slotID: slotID,
      paneContent: PaneContentRecord(
        id: paneContentID,
        displayIndex: paneDisplayIndex,
        kind: .terminal,
        fallbackTitle: "Terminal \(paneDisplayIndex)"
      )
    )
  }

  @discardableResult
  public func applyBonsplitLayoutSnapshot(
    _ snapshot: WorkspaceTabLayoutState,
    to tabID: WorkspaceTabID? = nil,
    appendingPaneContent paneContent: PaneContentRecord? = nil,
    now: Date = Date()
  ) -> ApplyBonsplitLayoutSnapshotResult {
    let targetTabID = tabID ?? selectedTabID
    guard let index = tabs.firstIndex(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    var contentIDs = Set(tabs[index].paneContents.map(\.id))
    if let paneContent {
      contentIDs.insert(paneContent.id)
    }

    let validationResult = snapshot.validationResult(contentIDs: contentIDs)
    guard validationResult == .valid else {
      if case let .invalid(reason) = validationResult {
        return .rejected(reason)
      }
      return .rejected("invalid_layout")
    }

    tabs[index].layoutState = snapshot
    if let paneContent, !tabs[index].paneContents.contains(where: { $0.id == paneContent.id }) {
      tabs[index].paneContents.append(paneContent)
    }
    tabs[index].updatedAt = now
    return .applied(targetTabID)
  }

  private static func makeTab(
    id: WorkspaceTabID,
    displayIndex: Int,
    paneID: PaneContentID,
    slotID: PaneSlotID,
    now: Date
  ) -> WorkspaceTabRecord {
    let pane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .terminal,
      fallbackTitle: "Terminal 1"
    )

    return WorkspaceTabRecord(
      id: id,
      displayIndex: displayIndex,
      fallbackTitle: "Tab \(displayIndex)",
      layoutState: .initial(slotID: slotID, paneContentID: paneID, now: now),
      paneContents: [pane],
      focusState: WorkspaceTabFocusState(),
      createdAt: now,
      updatedAt: now
    )
  }

  private func nextPaneDisplayIndex(for tabID: WorkspaceTabID) -> Int {
    guard let tab = tabs.first(where: { $0.id == tabID }) else {
      return 1
    }
    return (tab.paneContents.map(\.displayIndex).max() ?? 0) + 1
  }

  private func reindexTabs(updatedAt: Date? = nil) {
    tabs = tabs.enumerated().map { offset, tab in
      var tab = tab
      tab.displayIndex = offset + 1
      tab.fallbackTitle = "Tab \(tab.displayIndex)"
      if let updatedAt {
        tab.updatedAt = updatedAt
      }
      return tab
    }
  }
}
