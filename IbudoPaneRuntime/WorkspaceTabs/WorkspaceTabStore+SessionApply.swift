import Foundation
import IbudoCore

/// What the server's rows said before the batch being applied, for the merge that keeps a
/// device's own edits: a live value that differs from the saved one is the device's.
public struct SessionSavedValues: Equatable, Sendable {
  public var terminalDirectories: [PaneContentID: String]
  public var tabTitle: String?

  public init(
    terminalDirectories: [PaneContentID: String] = [:],
    tabTitle: String? = nil
  ) {
    self.terminalDirectories = terminalDirectories
    self.tabTitle = tabTitle
  }
}

extension WorkspaceTabStore {
  /// Replaces the tab in place, keeping this device's view state, or appends it. Order is set
  /// separately by `orderSessionTabs`; selection is never touched.
  @discardableResult
  public func installSessionTab(_ record: WorkspaceTabRecord, saved: SessionSavedValues) -> Bool {
    // A pane moved from another tab keeps its live state. A batch installs tabs before it removes
    // the emptied one, so the old record is still here.
    var record = record
    let elsewhere = tabs.filter { $0.id != record.id }.flatMap(\.paneContents)
    for index in record.paneContents.indices {
      let id = record.paneContents[index].id
      guard let previous = elsewhere.first(where: { $0.id == id }) else { continue }
      record.paneContents[index].preserveViewerState(
        from: previous, savedTerminalDirectory: saved.terminalDirectories[id])
      record.paneContents[index].preserveLocalPaneState(from: previous)
    }
    if let index = tabs.firstIndex(where: { $0.id == record.id }) {
      tabs[index] = mergingLocalState(of: tabs[index], into: record, saved: saved)
    } else {
      tabs.append(record)
    }
    if floatingTabID != nil { reindexTabs() }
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
    if selectedTabID == id {
      // The nearest tab before it, else after it. The floating tab only when it is all there is.
      let preceding = tabs[..<index].last { $0.id != floatingTabID }
      selectedTabID =
        (preceding ?? tabs[index...].first { $0.id != floatingTabID } ?? tabs[0]).id
    }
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
      savedWorkspaceTabTitle: saved.tabTitle)
    let leafSlotIDs = Set(tab.layoutState.root.leafSlotIDs)
    tab.layoutState.lastGeometrySnapshot = previous.layoutState.lastGeometrySnapshot.map {
      LayoutGeometrySnapshot(
        frames: $0.frames.filter { leafSlotIDs.contains($0.slotID) }, capturedAt: $0.capturedAt)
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
    if let live = previous.diffContext, let incoming = diffContext {
      let sameSource = incoming.capturedSource.hasSameStableIdentity(as: live.capturedSource)
      diffContext = incoming.replacingSelectedFile(sameSource ? live.selectedFile : nil)
        .replacingDisplayMode(live.displayMode)
        .replacingFileRailState(live.fileRailState)
        .replacingRendererRestoreState(sameSource ? live.rendererRestoreState : .init())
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
      browserContext?.portNotice = live.portNotice
    }
  }
}
