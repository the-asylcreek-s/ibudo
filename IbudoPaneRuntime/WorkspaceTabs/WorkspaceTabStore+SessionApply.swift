import Foundation
import IbudoCore

/// What the server's rows said before the batch being applied, for the merge that keeps a
/// device's own edits: a live value that differs from the saved one is the device's.
public struct SessionSavedValues: Equatable, Sendable {
  public var terminalDirectories: [PaneContentID: String]
  public var paneTitles: [PaneContentID: String]
  public var tabTitle: String?

  public init(
    terminalDirectories: [PaneContentID: String] = [:],
    paneTitles: [PaneContentID: String] = [:],
    tabTitle: String? = nil
  ) {
    self.terminalDirectories = terminalDirectories
    self.paneTitles = paneTitles
    self.tabTitle = tabTitle
  }
}

extension WorkspaceTabStore {
  /// Replaces the tab in place, keeping this device's view state, or appends it. Order is set
  /// separately by `orderSessionTabs`; selection is never touched.
  @discardableResult
  public func installSessionTab(_ record: WorkspaceTabRecord, saved: SessionSavedValues) -> Bool {
    if let index = tabs.firstIndex(where: { $0.id == record.id }) {
      tabs[index] = mergingLocalState(of: tabs[index], into: record, saved: saved)
    } else {
      tabs.append(record)
    }
    pruneSessionBookkeeping()
    nextPaneSlotIndex = max(
      nextPaneSlotIndex,
      Self.nextNumericSuffix(
        after: record.layoutState.slotRecords.map(\.id.rawValue), prefix: "slot-")
    )
    return true
  }

  /// False for an unknown tab and for the last tab, which a store cannot lose.
  @discardableResult
  public func removeSessionTab(_ id: WorkspaceTabID) -> Bool {
    guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == id }) else { return false }
    tabs.remove(at: index)
    reindexTabs()
    if selectedTabID == id { selectedTabID = tabs[max(index - 1, 0)].id }
    pruneSessionBookkeeping()
    return true
  }

  /// Tabs missing from `ids` keep their relative order after the listed ones.
  public func orderSessionTabs(_ ids: [WorkspaceTabID]) {
    var remaining = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var ordered = ids.compactMap { remaining.removeValue(forKey: $0) }
    ordered += tabs.filter { remaining[$0.id] != nil }
    tabs = ordered
    reindexTabs()
  }

  private func mergingLocalState(
    of previous: WorkspaceTabRecord, into record: WorkspaceTabRecord, saved: SessionSavedValues
  ) -> WorkspaceTabRecord {
    var tab = preservingPresentation(
      of: previous, in: record, savedTerminalDirectories: saved.terminalDirectories,
      savedPaneTitles: saved.paneTitles, savedWorkspaceTabTitle: saved.tabTitle)
    let leafSlotIDs = Set(tab.layoutState.root.leafSlotIDs)
    tab.layoutState.lastGeometrySnapshot = previous.layoutState.lastGeometrySnapshot.map {
      LayoutGeometrySnapshot(
        frames: $0.frames.filter { leafSlotIDs.contains($0.slotID) }, capturedAt: $0.capturedAt)
    }
    let previousPanes = Dictionary(
      previous.paneContents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    for index in tab.paneContents.indices {
      if let previousPane = previousPanes[tab.paneContents[index].id] {
        tab.paneContents[index].preserveLocalPaneState(from: previousPane)
      }
    }
    return tab
  }

  private func pruneSessionBookkeeping() {
    let sshIDs = Set(tabs.flatMap(\.paneContents).filter { $0.kind == .sshTerminal }.map(\.id))
    sshRemoteCapabilityGenerations = sshRemoteCapabilityGenerations.filter {
      sshIDs.contains($0.key)
    }
  }
}

extension PaneContentRecord {
  /// Fields the rows never carry for panes of the same id and kind: they belong to this device.
  mutating func preserveLocalPaneState(from previous: PaneContentRecord) {
    guard kind == previous.kind else { return }
    if let live = previous.filePreviewContext {
      filePreviewContext?.scroll = live.scroll
      filePreviewContext?.selection = live.selection
    }
    if let live = previous.diffContext {
      diffContext = diffContext?.replacingSelectedFile(live.selectedFile)
        .replacingDisplayMode(live.displayMode)
        .replacingFileRailState(live.fileRailState)
        .replacingRendererRestoreState(live.rendererRestoreState)
    }
    if let live = previous.browserContext {
      // The page is this Mac's own: a peer pointing the pane elsewhere must not move it.
      browserContext?.currentURL = live.currentURL
      browserContext?.title = live.title
      browserContext?.lastCommittedURL = live.lastCommittedURL
      browserContext?.isLoading = live.isLoading
      browserContext?.estimatedProgress = live.estimatedProgress
      browserContext?.canGoBack = live.canGoBack
      browserContext?.canGoForward = live.canGoForward
      browserContext?.lastError = live.lastError
    }
  }
}
