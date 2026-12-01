import Foundation
import IbudoCore

extension WorkspaceTabStore {
  public func reservePlaceholderPaneIdentity(
    for tabID: WorkspaceTabID? = nil,
    inheritingFrom sourcePaneContentID: PaneContentID? = nil,
    paneID: PaneContentID? = nil, slotID reservedSlotID: PaneSlotID? = nil
  ) -> ReservedPanePlaceholder {
    let targetTabID = tabID ?? selectedTabID
    let availableSlotID = reservedSlotID.flatMap { slotID in
      let tab = tabs.first { $0.id == targetTabID }
      return tab?.layoutState.slotRecords.contains { $0.id == slotID } == true ? nil : slotID
    }
    let slotID = availableSlotID ?? PaneSlotID("slot-\(nextPaneSlotIndex)")
    nextPaneSlotIndex += 1
    let paneContent = makeLocalTerminalPaneContent(
      inheritingFrom: sourcePaneContentID,
      in: targetTabID, paneID: paneID
    )

    return ReservedPanePlaceholder(
      slotID: slotID,
      paneContent: paneContent
    )
  }

  @discardableResult
  public func createLocalTerminalPane(
    inheritingFrom sourcePaneContentID: PaneContentID? = nil,
    in tabID: WorkspaceTabID? = nil,
    paneID: PaneContentID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabLocalTerminalCreateResult {
    let targetTabID = tabID ?? selectedTabID
    guard let tab = tabs.first(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    let pane = makeLocalTerminalPaneContent(
      inheritingFrom: sourcePaneContentID,
      in: targetTabID, paneID: paneID
    )
    var snapshot = tab.layoutState
    snapshot.appendContent(pane.id, now: now)

    switch applyBonsplitLayoutSnapshot(
      snapshot, to: targetTabID, appendingPaneContent: pane, now: now)
    {
    case .applied:
      return .created(pane.id)
    case .rejected(let reason):
      return .layoutRejected(reason)
    case .tabNotFound(let tabID):
      return .tabNotFound(tabID)
    }
  }

  @discardableResult
  public func createSSHTerminalPane(
    launchIdentity: SSHPaneLaunchIdentity,
    in tabID: WorkspaceTabID? = nil, paneID: PaneContentID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabSSHTerminalCreateResult {
    let targetTabID = tabID ?? selectedTabID
    guard let tab = tabs.first(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    let pane = makeSSHTerminalPaneContent(launchIdentity: launchIdentity, in: targetTabID, paneID: paneID)
    var snapshot = tab.layoutState
    snapshot.appendContent(pane.id, now: now)

    switch applyBonsplitLayoutSnapshot(
      snapshot, to: targetTabID, appendingPaneContent: pane, now: now)
    {
    case .applied:
      return .created(pane.id)
    case .rejected(let reason):
      return .layoutRejected(reason)
    case .tabNotFound(let tabID):
      return .tabNotFound(tabID)
    }
  }

  @discardableResult
  public func createOrFocusLocalFilePreviewPane(
    location: LocalFileLocation,
    in tabID: WorkspaceTabID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabLocalFilePreviewCreateResult {
    createOrFocusLocalFilePreviewPane(
      context: FilePreviewPaneContext(location: location),
      in: tabID,
      now: now
    )
  }

  @discardableResult
  public func createOrFocusLocalFilePreviewPane(
    context: FilePreviewPaneContext,
    in tabID: WorkspaceTabID? = nil,
    inSplitContaining sourcePaneID: PaneContentID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabLocalFilePreviewCreateResult {
    let targetTabID = tabID ?? selectedTabID
    guard let tab = tabs.first(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    guard !context.location.path.isEmpty else {
      return .invalidContext
    }

    if let existingPane = tab.paneContents.first(where: {
      $0.kind == .filePreview
        && $0.filePreviewContext?.location.matchesSameFile(context.location) == true
    }) {
      switch selectPaneContent(existingPane.id, in: targetTabID, now: now) {
      case .focused, .unchanged:
        return .focusedExisting(existingPane.id)
      case .tabNotFound(let tabID):
        return .tabNotFound(tabID)
      case .notFound:
        return .layoutRejected("file_preview_focus_missing")
      case .restored, .cleared:
        return .layoutRejected("file_preview_focus_rejected")
      }
    }

    var snapshot = tab.layoutState
    // The requesting pane may have closed since; then fall back to the selected slot.
    if let sourcePaneID,
      let slot = snapshot.slotRecords.first(where: { $0.contentIDs.contains(sourcePaneID) })
    {
      snapshot.selectedSlotID = slot.id
    }
    let pane = makeLocalFilePreviewPaneContent(context: context, in: targetTabID)
    snapshot.appendContent(pane.id, now: now)

    switch applyBonsplitLayoutSnapshot(
      snapshot, to: targetTabID, appendingPaneContent: pane, now: now)
    {
    case .applied:
      return .created(pane.id)
    case .rejected(let reason):
      return .layoutRejected(reason)
    case .tabNotFound(let tabID):
      return .tabNotFound(tabID)
    }
  }

  @discardableResult
  public func createBrowserPane(
    context: BrowserPaneContext,
    targeting paneContentID: PaneContentID? = nil,
    in tabID: WorkspaceTabID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabBrowserCreateResult {
    let targetTabID = tabID ?? selectedTabID
    guard let tab = tabs.first(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    guard isValidBrowserContext(context) else {
      return .invalidContext
    }

    if let paneContentID {
      guard let tabIndex = tabs.firstIndex(where: { $0.id == targetTabID }) else {
        return .tabNotFound(targetTabID)
      }
      guard let existingPane = tab.paneContents.first(where: { $0.id == paneContentID }) else {
        return .layoutRejected("browser_target_missing")
      }
      guard existingPane.kind == .browser else {
        return .invalidContext
      }

      let contextIsUnchanged = existingPane.browserContext == context
      let previousFocusState = tabs[tabIndex].focusState
      switch selectPaneContent(paneContentID, in: targetTabID, now: now) {
      case .focused, .unchanged:
        if contextIsUnchanged {
          return .focusedExisting(paneContentID)
        }
        guard updateBrowserPaneContext(context, for: paneContentID) else {
          tabs[tabIndex].focusState = previousFocusState
          return .invalidContext
        }
        return .focusedExisting(paneContentID)
      case .tabNotFound(let tabID):
        return .tabNotFound(tabID)
      case .notFound:
        return .layoutRejected("browser_target_missing")
      case .restored, .cleared:
        return .layoutRejected("browser_focus_rejected")
      }
    }

    let pane = makeBrowserPaneContent(context: context, in: targetTabID)
    var snapshot = tab.layoutState
    snapshot.appendContent(pane.id, now: now)

    switch applyBonsplitLayoutSnapshot(
      snapshot, to: targetTabID, appendingPaneContent: pane, now: now)
    {
    case .applied:
      return .created(pane.id)
    case .rejected(let reason):
      return .layoutRejected(reason)
    case .tabNotFound(let tabID):
      return .tabNotFound(tabID)
    }
  }

  @discardableResult
  public func createOrFocusChangesPane(
    context: ChangesPaneContext?,
    in tabID: WorkspaceTabID? = nil,
    now: Date = Date()
  ) -> WorkspaceTabChangesPaneCreateResult {
    let targetTabID = tabID ?? selectedTabID
    guard let context else {
      return .invalidContext
    }
    guard let tab = tabs.first(where: { $0.id == targetTabID }) else {
      return .tabNotFound(targetTabID)
    }

    if let existingPane = preferredChangesPane(matching: context, in: targetTabID) {
      if let tabIndex = tabs.firstIndex(where: { $0.id == targetTabID }),
        let paneIndex = tabs[tabIndex].paneContents.firstIndex(where: { $0.id == existingPane.id }),
        let existingContext = tabs[tabIndex].paneContents[paneIndex].changesContext
      {
        tabs[tabIndex].paneContents[paneIndex].changesContext =
          mergedChangesContext(existingContext, activating: context)
      }
      switch selectPaneContent(existingPane.id, in: targetTabID, now: now) {
      case .focused, .unchanged:
        return .focusedExisting(existingPane.id)
      case .tabNotFound(let tabID):
        return .tabNotFound(tabID)
      case .notFound:
        return .layoutRejected("changes_focus_missing")
      case .restored, .cleared:
        return .layoutRejected("changes_focus_rejected")
      }
    }

    let pane = makeChangesPaneContent(context: context, in: targetTabID)
    var snapshot = tab.layoutState
    snapshot.appendContent(pane.id, now: now)

    switch applyBonsplitLayoutSnapshot(
      snapshot, to: targetTabID, appendingPaneContent: pane, now: now)
    {
    case .applied:
      return .created(pane.id)
    case .rejected(let reason):
      return .layoutRejected(reason)
    case .tabNotFound(let tabID):
      return .tabNotFound(tabID)
    }
  }

  private func mergedChangesContext(
    _ existing: ChangesPaneContext,
    activating incoming: ChangesPaneContext
  ) -> ChangesPaneContext {
    ChangesPaneContext(
      repoRoot: existing.repoRoot,
      sourceWorkspaceID: existing.sourceWorkspaceID,
      sourceWorkspaceTabID: existing.sourceWorkspaceTabID,
      sourcePaneContentID: existing.sourcePaneContentID,
      openedFromPanelMode: existing.openedFromPanelMode,
      selectedFile: incoming.selectedFile ?? existing.selectedFile,
      diffMode: incoming.diffMode,
      displayMode: existing.displayMode,
      fileRailState: existing.fileRailState,
      rendererRestoreState: existing.rendererRestoreState,
      capturedSource: incoming.capturedSource
    )
  }

  public func preferredChangesPane(
    matching context: ChangesPaneContext,
    in tabID: WorkspaceTabID? = nil
  ) -> PaneContentRecord? {
    let targetTabID = tabID ?? selectedTabID
    guard let tab = tabs.first(where: { $0.id == targetTabID }) else { return nil }
    let matches = tab.paneContents.filter {
      $0.kind == .changes
        && $0.changesContext?.hasSameStableIdentity(as: context) == true
    }
    if let selectedPaneID = tab.focusState.selectedPaneContentID,
      let selected = matches.first(where: { $0.id == selectedPaneID })
    {
      return selected
    }
    for paneID in tab.focusState.focusHistory {
      if let recent = matches.first(where: { $0.id == paneID }) { return recent }
    }
    return matches.first
  }

  public func reserveSSHTerminalPaneContent(
    launchIdentity: SSHPaneLaunchIdentity,
    in tabID: WorkspaceTabID? = nil, paneID: PaneContentID? = nil
  ) -> PaneContentRecord? {
    let targetTabID = tabID ?? selectedTabID
    guard tabs.contains(where: { $0.id == targetTabID }) else {
      return nil
    }
    return makeSSHTerminalPaneContent(launchIdentity: launchIdentity, in: targetTabID, paneID: paneID)
  }

  public func reserveLocalTerminalPaneContent(
    inheritingFrom sourcePaneContentID: PaneContentID? = nil,
    in tabID: WorkspaceTabID? = nil, paneID: PaneContentID? = nil
  ) -> PaneContentRecord? {
    let targetTabID = tabID ?? selectedTabID
    guard tabs.contains(where: { $0.id == targetTabID }) else {
      return nil
    }
    return makeLocalTerminalPaneContent(
      inheritingFrom: sourcePaneContentID,
      in: targetTabID, paneID: paneID
    )
  }

  public func reserveLocalFilePreviewPaneContent(
    context: FilePreviewPaneContext,
    in tabID: WorkspaceTabID? = nil
  ) -> PaneContentRecord? {
    let targetTabID = tabID ?? selectedTabID
    guard tabs.contains(where: { $0.id == targetTabID }) else {
      return nil
    }
    return makeLocalFilePreviewPaneContent(context: context, in: targetTabID)
  }

  public func reserveBrowserPaneContent(
    context: BrowserPaneContext,
    in tabID: WorkspaceTabID? = nil
  ) -> PaneContentRecord? {
    let targetTabID = tabID ?? selectedTabID
    guard tabs.contains(where: { $0.id == targetTabID }), isValidBrowserContext(context) else {
      return nil
    }
    return makeBrowserPaneContent(context: context, in: targetTabID)
  }

  public func reserveChangesPaneContent(
    context: ChangesPaneContext,
    in tabID: WorkspaceTabID? = nil
  ) -> PaneContentRecord? {
    let targetTabID = tabID ?? selectedTabID
    guard tabs.contains(where: { $0.id == targetTabID }) else {
      return nil
    }
    return makeChangesPaneContent(context: context, in: targetTabID)
  }

  private func makeSSHTerminalPaneContent(
    launchIdentity: SSHPaneLaunchIdentity,
    in tabID: WorkspaceTabID, paneID: PaneContentID?
  ) -> PaneContentRecord {
    let sshContext = SSHTerminalPaneContext(launchIdentity: launchIdentity)
    return PaneContentRecord(
      id: paneID ?? nextFreshPaneContentID(),
      displayIndex: nextPaneDisplayIndex(for: tabID),
      kind: .sshTerminal,
      terminalContext: nil,
      sshTerminalContext: sshContext,
      fallbackTitle: "ssh \(sshContext.resolvedDisplayLabel)"
    )
  }

  private func makeLocalTerminalPaneContent(
    inheritingFrom sourcePaneContentID: PaneContentID?,
    in tabID: WorkspaceTabID, paneID: PaneContentID? = nil
  ) -> PaneContentRecord {
    let displayIndex = nextPaneDisplayIndex(for: tabID)
    let inheritedCWD =
      tabs.first { $0.id == tabID }
      .map { terminalCWD(in: $0, inheritingFrom: sourcePaneContentID) }
      ?? defaultTerminalCWD
    return PaneContentRecord(
      id: paneID ?? nextFreshPaneContentID(),
      displayIndex: displayIndex,
      kind: .terminal,
      terminalContext: TerminalPaneContext(requestedCWD: inheritedCWD),
      fallbackTitle: "Terminal \(displayIndex)"
    )
  }

  private func makeLocalFilePreviewPaneContent(
    context: FilePreviewPaneContext,
    in tabID: WorkspaceTabID
  ) -> PaneContentRecord {
    let displayIndex = nextPaneDisplayIndex(for: tabID)
    return PaneContentRecord(
      id: nextFreshPaneContentID(),
      displayIndex: displayIndex,
      kind: .filePreview,
      filePreviewContext: context,
      fallbackTitle: "Preview \(displayIndex)"
    )
  }

  private func makeBrowserPaneContent(
    context: BrowserPaneContext,
    in tabID: WorkspaceTabID
  ) -> PaneContentRecord {
    let displayIndex = nextPaneDisplayIndex(for: tabID)
    return PaneContentRecord(
      id: nextFreshPaneContentID(),
      displayIndex: displayIndex,
      kind: .browser,
      browserContext: context,
      fallbackTitle: "Browser \(displayIndex)"
    )
  }

  private func makeChangesPaneContent(
    context: ChangesPaneContext,
    in tabID: WorkspaceTabID
  ) -> PaneContentRecord {
    let displayIndex = nextPaneDisplayIndex(for: tabID)
    return PaneContentRecord(
      id: nextFreshPaneContentID(),
      displayIndex: displayIndex,
      kind: .changes,
      changesContext: context,
      fallbackTitle: "Changes \(displayIndex)"
    )
  }
}
