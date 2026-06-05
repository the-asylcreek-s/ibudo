import Foundation
import IbudoCore

@MainActor
public final class WorkspaceTabStore {
  public private(set) var tabs: [WorkspaceTabRecord]
  public private(set) var selectedTabID: WorkspaceTabID
  private weak var lifecycleRecorder: WorkspaceTabLifecycleRecording?
  private var nextPaneSlotIndex: Int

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
    self.lifecycleRecorder = lifecycleRecorder
    self.tabs = [tab]
    self.selectedTabID = tab.id
  }

  public func createTab(now: Date = Date()) -> WorkspaceTabCreateResult {
    let displayIndex = tabs.count + 1
    let paneSlotIndex = nextPaneSlotIndex
    nextPaneSlotIndex += 1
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
      fallbackTitle: "Terminal"
    )

    return WorkspaceTabRecord(
      id: id,
      displayIndex: displayIndex,
      fallbackTitle: "Tab \(displayIndex)",
      layoutState: .pending(slotID: slotID),
      paneContents: [pane],
      focusState: WorkspaceTabFocusState(),
      createdAt: now,
      updatedAt: now
    )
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
