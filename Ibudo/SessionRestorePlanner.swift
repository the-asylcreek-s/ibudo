import CoreGraphics
import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

@MainActor
struct SessionRestorePlanner {
  var defaultTerminalCWD: String
  let rowDecoder: SessionRestoreRowDecoder

  init(
    defaultTerminalCWD: String,
    decoder: JSONDecoder = SessionRestoreRowDecoder.makeDecoder(),
    usesReportedCWDForRelaunch: Bool = true
  ) {
    self.defaultTerminalCWD = defaultTerminalCWD
    rowDecoder = SessionRestoreRowDecoder(
      decoder: decoder, usesReportedCWDForRelaunch: usesReportedCWDForRelaunch)
  }

  func plan(
    from rows: SessionRowSnapshot,
    restoreOnStartup: IbudoConfig.RestoreOnStartup
  ) throws -> SessionRestorePlan {
    let sawSessionRows =
      !rows.windows.isEmpty || !rows.workspaces.isEmpty || !rows.workspaceTabs.isEmpty
      || !rows.paneTabs.isEmpty
      || !rows.layoutSnapshots.isEmpty
    guard restoreOnStartup == .lastSession else {
      var plan = SessionRestorePlan.disabledPlan()
      plan.preservesExistingRowsOnFreshStartup = sawSessionRows
      return plan
    }

    let decodedRows = rowDecoder.decodeRows(rows)
    var warnings = decodedRows.warnings
    let window = decodedRows.window
    let rowSelectedWorkspaceID = window?.rowSelectedWorkspaceID
    let workspaceRowsPresent = !rows.workspaces.isEmpty
    let panes = decodedRows.panes.compactMap(restoredPane)

    if !sawSessionRows {
      return .defaultPlan(
        defaultTerminalCWD: defaultTerminalCWD, mode: .emptyDefault, warnings: warnings)
    }

    guard workspaceRowsPresent || !decodedRows.tabs.isEmpty || !rows.windows.isEmpty else {
      if warnings.isEmpty {
        var plan = SessionRestorePlan.defaultPlan(
          defaultTerminalCWD: defaultTerminalCWD,
          mode: .emptyDefault,
          warnings: warnings
        )
        plan.preservesExistingRowsOnFreshStartup = sawSessionRows
        return plan
      }
      var plan = SessionRestorePlan.recoveredDefaultPlan(
        defaultTerminalCWD: defaultTerminalCWD,
        warnings: warnings
      )
      plan.preservesExistingRowsOnFreshStartup = sawSessionRows
      return plan
    }

    let plannedWorkspaces = buildWorkspaces(
      decodedRows.workspaces,
      tabs: decodedRows.tabs,
      panes: panes,
      layouts: decodedRows.layouts,
      window: window,
      rowSelectedWorkspaceID: rowSelectedWorkspaceID,
      workspaceRowsPresent: workspaceRowsPresent,
      warnings: &warnings
    )
    let selectedWorkspaceID = resolvedSelectedWorkspaceID(
      window: window,
      rowSelectedWorkspaceID: rowSelectedWorkspaceID,
      workspaces: plannedWorkspaces,
      warnings: &warnings
    )
    let workspacesWithWarnings = attributeWarnings(warnings, to: plannedWorkspaces)
    return SessionRestorePlan(
      mode: .restored,
      window: restoredWindow(from: window),
      selectedWorkspaceID: selectedWorkspaceID,
      workspaces: workspacesWithWarnings,
      restoredTerminalPaneIDs:
        panes
        .filter { $0.source == RestoredPaneSource.restored && $0.record.kind == .terminal }
        .map { $0.record.id },
      restoredSSHTerminalPaneIDs:
        panes
        .filter { $0.source == RestoredPaneSource.restored && $0.record.kind == .sshTerminal }
        .map { $0.record.id },
      warnings: warnings,
      preservesExistingRowsOnFreshStartup: sawSessionRows
    )
  }

  private func buildTab(
    _ tab: DecodedSessionTab,
    displayIndex: Int,
    panes originalPanes: [PlannedPane],
    layouts: DecodedSessionLayouts,
    warnings: inout [SessionRestoreWarning]
  ) -> WorkspaceTabRecord {
    if originalPanes.isEmpty {
      warn(
        "missing_restorable_panes", "Workspace tab has no usable pane records", tab.id.rawValue,
        &warnings)
    }
    let panes = originalPanes.isEmpty ? [recoveredPane(for: tab.id)] : originalPanes
    let paneRecords = panes.enumerated().map { index, pane in
      var record = pane.record
      record.displayIndex = index + 1
      record.fallbackTitle = paneFallbackTitle(
        pane.payload, displayIndex: index + 1, source: pane.source)
      return record
    }
    let paneIDs = paneRecords.map(\.id)
    let layoutState: WorkspaceTabLayoutState
    switch layouts.resolve(tabID: tab.id, paneIDs: paneIDs) {
    case .restored(let layout):
      layoutState = layout
    case .recovery(let warning):
      warnings.append(warning)
      layoutState = recoveredLayout(tabID: tab.id, paneIDs: paneIDs)
    }
    let focusState = focusState(payload: tab.payload, paneRecords: paneRecords)

    return WorkspaceTabRecord(
      id: tab.id,
      displayIndex: displayIndex,
      userTitleOverride: tab.payload.titleOverride,
      fallbackTitle: tabFallbackTitle(displayIndex: displayIndex),
      layoutState: layoutState,
      paneContents: paneRecords,
      sidebarState: tab.payload.sidebarState.runtimeState(),
      focusState: focusState,
      createdAt: tab.payload.createdAt,
      updatedAt: tab.payload.updatedAt
    )
  }

  private func restoredPane(_ pane: DecodedSessionPane) -> PlannedPane? {
    let record: PaneContentRecord
    let source: RestoredPaneSource
    switch pane.context {
    case .terminal(let context):
      guard let context else {
        return nil
      }
      record = PaneContentRecord(
        id: pane.id,
        displayIndex: pane.position,
        kind: .terminal,
        terminalContext: context,
        titleOverride: pane.payload.titleOverride,
        fallbackTitle: pane.payload.lastProgramTitle ?? pane.payload.generatedTitle
      )
      source = .restored
    case .sshTerminal(let context):
      record = PaneContentRecord(
        id: pane.id,
        displayIndex: pane.position,
        kind: .sshTerminal,
        sshTerminalContext: context,
        titleOverride: pane.payload.titleOverride,
        fallbackTitle: pane.payload.lastProgramTitle ?? pane.payload.generatedTitle
      )
      source = context == nil ? .unavailable : .restored
    case .filePreview(let context):
      guard let context else {
        return nil
      }
      record = PaneContentRecord(
        id: pane.id,
        displayIndex: pane.position,
        kind: .filePreview,
        filePreviewContext: context,
        titleOverride: pane.payload.titleOverride,
        fallbackTitle: pane.payload.generatedTitle
      )
      source = .unavailable
    case .browser(let context):
      let browserContext: BrowserPaneContext
      switch context {
      case .restored(let restoredContext):
        browserContext = restoredContext
      case .failure(let code, let message):
        browserContext = browserRestoreFailure(code: code, message: message)
      }
      record = PaneContentRecord(
        id: pane.id,
        displayIndex: pane.position,
        kind: .browser,
        browserContext: browserContext,
        titleOverride: pane.payload.titleOverride,
        fallbackTitle: pane.payload.generatedTitle
      )
      source = .unavailable
    case .diff(let context):
      guard let context else {
        return nil
      }
      record = PaneContentRecord(
        id: pane.id,
        displayIndex: pane.position,
        kind: .diff,
        diffContext: context,
        titleOverride: pane.payload.titleOverride,
        fallbackTitle: pane.payload.generatedTitle
      )
      source = .unavailable
    case .unsupported:
      return nil
    }
    return PlannedPane(
      workspaceTabID: pane.workspaceTabID,
      record: record,
      payload: pane.payload,
      position: pane.position,
      source: source
    )
  }

  private func browserRestoreFailure(code: String, message: String) -> BrowserPaneContext {
    BrowserPaneContext(
      profileID: BrowserProfileID(rawValue: "__restore_failure__")!,
      lastError: BrowserPaneError(code: code, message: message)
    )
  }

  private func recoveredLayout(tabID: WorkspaceTabID, paneIDs: [PaneContentID])
    -> WorkspaceTabLayoutState
  {
    let slotIDs = paneIDs.indices.map { PaneSlotID("recovered-slot-\(tabID.rawValue)-\($0 + 1)") }
    let root: SerializedSplitLayoutNode = slotIDs.dropFirst().reduce(.leaf(slotID: slotIDs[0])) {
      partial, slotID in
      .split(
        SerializedSplitLayoutBranch(
          id: "recovered-branch-\(tabID.rawValue)-\(slotID.rawValue)",
          axis: .horizontal,
          ratio: 0.5,
          first: partial,
          second: .leaf(slotID: slotID)
        )
      )
    }
    return WorkspaceTabLayoutState(
      root: root,
      selectedSlotID: slotIDs.first,
      slotRecords: zip(slotIDs, paneIDs).map { slotID, paneID in
        PaneSlotRecord(
          id: slotID,
          contentIDs: [paneID],
          selectedContentID: paneID,
          createdAt: Date(timeIntervalSince1970: 0),
          updatedAt: Date(timeIntervalSince1970: 0)
        )
      }
    )
  }

  private func recoveredPane(for tabID: WorkspaceTabID) -> PlannedPane {
    let payload = SessionPanePayloadV1(
      version: 1,
      workspaceTabID: tabID.rawValue,
      paneContentID: "recovered-pane-\(tabID.rawValue)",
      kind: PaneKind.terminal.rawValue,
      generatedTitle: "Terminal 1",
      lastProgramTitle: nil,
      terminalContext: TerminalPaneContext(requestedCWD: defaultTerminalCWD),
      sshTerminalContext: nil,
      sanitizedEnvironmentOverrides: [:],
      browserContext: nil,
      filePreviewContext: nil,
      diffContext: nil,
      capturedPanelContext: nil,
      createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 0)
    )
    return PlannedPane(
      workspaceTabID: tabID,
      record: PaneContentRecord(
        id: PaneContentID(payload.paneContentID),
        displayIndex: 1,
        kind: .terminal,
        terminalContext: TerminalPaneContext(requestedCWD: defaultTerminalCWD),
        fallbackTitle: "Terminal 1"
      ),
      payload: payload,
      position: 1,
      source: .recovered
    )
  }

  private func recoveredTab(for workspaceID: WorkspaceID) -> DecodedSessionTab {
    let tabID = WorkspaceTabID("recovered-tab-\(workspaceID.rawValue)")
    let payload = SessionWorkspaceTabPayloadV2(
      workspaceID: workspaceID.rawValue,
      workspaceTabID: tabID.rawValue,
      generatedTitle: "Tab 1",
      lastProgramTitle: nil,
      selectedPaneContentID: nil,
      lastFocusedTerminalLikePaneContentID: nil,
      focusHistory: [],
      sidebarState: SessionRightSidebarPayloadV1(RightSidebarTabState()),
      createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 0)
    )
    return DecodedSessionTab(id: tabID, workspaceID: workspaceID, payload: payload, position: 1)
  }

  private func baseWorkspace(
    selectedTabID: String?,
    tabs: [WorkspaceTabRecord]
  ) -> RestoredSessionWorkspace {
    RestoredSessionWorkspace(
      id: WorkspaceStore.defaultWorkspaceID,
      displayIndex: 1,
      name: "base",
      isDefault: true,
      selectedTabID: selectedTabID.flatMap { rawID in
        let id = WorkspaceTabID(rawID)
        return tabs.contains { $0.id == id } ? id : tabs.first?.id
      } ?? tabs.first?.id,
      tabs: tabs,
      warnings: [],
      createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 0)
    )
  }

  private func recoveredBaseWorkspace() -> DecodedSessionWorkspace {
    DecodedSessionWorkspace(
      id: WorkspaceStore.defaultWorkspaceID,
      rowID: WorkspaceStore.defaultWorkspaceID.rawValue,
      payload: SessionWorkspacePayloadV1(
        workspaceID: WorkspaceStore.defaultWorkspaceID.rawValue,
        name: "base",
        isDefault: true,
        selectedWorkspaceTabID: nil,
        createdAt: Date(timeIntervalSince1970: 0),
        updatedAt: Date(timeIntervalSince1970: 0)
      ),
      position: 1
    )
  }

  private func buildWorkspaces(
    _ workspaces: [DecodedSessionWorkspace],
    tabs: [DecodedSessionTab],
    panes: [PlannedPane],
    layouts: DecodedSessionLayouts,
    window: DecodedSessionWindow?,
    rowSelectedWorkspaceID: WorkspaceID?,
    workspaceRowsPresent: Bool,
    warnings: inout [SessionRestoreWarning]
  ) -> [RestoredSessionWorkspace] {
    let tabsByWorkspace = Dictionary(grouping: tabs) { tab in
      tab.workspaceID
    }
    if !workspaceRowsPresent {
      let tabRecords = buildTabRecords(
        tabs,
        panes: panes,
        layouts: layouts,
        warnings: &warnings
      )
      if tabRecords.isEmpty {
        warn("missing_base_workspace", "Base workspace recovered", "base", &warnings)
        return [
          baseWorkspace(
            selectedTabID: nil,
            tabs: [
              buildTab(
                recoveredTab(for: WorkspaceStore.defaultWorkspaceID),
                displayIndex: 1,
                panes: [],
                layouts: layouts,
                warnings: &warnings
              )
            ])
        ]
      }
      warn(
        "legacy_workspace_recovered", "Legacy rows restored into recovered base workspace",
        "base", &warnings)
      return [baseWorkspace(selectedTabID: window?.legacySelectedWorkspaceTabID, tabs: tabRecords)]
    }

    var orderedWorkspaces = workspaces
    if !orderedWorkspaces.contains(where: { $0.id == WorkspaceStore.defaultWorkspaceID }) {
      warn(
        "missing_base_workspace", "Base workspace recovered",
        WorkspaceStore.defaultWorkspaceID.rawValue, &warnings)
      orderedWorkspaces.insert(recoveredBaseWorkspace(), at: 0)
    }
    return orderedWorkspaces.enumerated().map { index, workspace in
      var workspaceTabs = buildTabRecords(
        tabsByWorkspace[workspace.id] ?? [],
        panes: panes,
        layouts: layouts,
        warnings: &warnings
      )
      if workspaceTabs.isEmpty {
        warn(
          "workspace_missing_tabs", "Workspace has no usable tabs", workspace.id.rawValue, &warnings
        )
        workspaceTabs = [
          buildTab(
            recoveredTab(for: workspace.id),
            displayIndex: 1,
            panes: [],
            layouts: layouts,
            warnings: &warnings
          )
        ]
      }
      return RestoredSessionWorkspace(
        id: workspace.id,
        displayIndex: index + 1,
        name: workspace.id == WorkspaceStore.defaultWorkspaceID ? "base" : workspace.payload.name,
        isDefault: workspace.id == WorkspaceStore.defaultWorkspaceID,
        selectedTabID: selectedTab(
          workspace.payload.selectedWorkspaceTabID,
          tabs: workspaceTabs,
          recordID: workspace.id.rawValue,
          warnings: &warnings
        ),
        tabs: workspaceTabs,
        warnings: [],
        createdAt: workspace.payload.createdAt,
        updatedAt: workspace.payload.updatedAt
      )
    }
  }

  private func attributeWarnings(
    _ warnings: [SessionRestoreWarning],
    to workspaces: [RestoredSessionWorkspace]
  ) -> [RestoredSessionWorkspace] {
    workspaces.map { workspace in
      var workspace = workspace
      workspace.warnings = warnings.filter { warning in
        guard let recordID = warning.recordID else {
          return false
        }
        return workspaceWarningRecordIDs(for: workspace).contains(recordID)
      }
      return workspace
    }
  }

  private func workspaceWarningRecordIDs(for workspace: RestoredSessionWorkspace) -> Set<String> {
    var recordIDs = Set<String>()
    recordIDs.insert(workspace.id.rawValue)
    for tab in workspace.tabs {
      recordIDs.insert(tab.id.rawValue)
      for pane in tab.paneContents {
        recordIDs.insert(pane.id.rawValue)
      }
    }
    return recordIDs
  }

  private func resolvedSelectedWorkspaceID(
    window: DecodedSessionWindow?,
    rowSelectedWorkspaceID: WorkspaceID?,
    workspaces: [RestoredSessionWorkspace],
    warnings: inout [SessionRestoreWarning]
  ) -> WorkspaceID? {
    let validIDs = Set(workspaces.map(\.id))
    if let rowSelectedWorkspaceID,
      validIDs.contains(rowSelectedWorkspaceID)
    {
      return rowSelectedWorkspaceID
    }
    if let payloadSelectedWorkspaceID = window?.payloadSelectedWorkspaceID,
      validIDs.contains(payloadSelectedWorkspaceID)
    {
      return payloadSelectedWorkspaceID
    }
    if window != nil {
      warn("selected_workspace_missing", "Selected workspace was recovered to base", nil, &warnings)
    }
    return validIDs.contains(WorkspaceStore.defaultWorkspaceID)
      ? WorkspaceStore.defaultWorkspaceID
      : workspaces.first?.id
  }

  private func buildTabRecords(
    _ tabs: [DecodedSessionTab],
    panes: [PlannedPane],
    layouts: DecodedSessionLayouts,
    warnings: inout [SessionRestoreWarning]
  ) -> [WorkspaceTabRecord] {
    tabs.enumerated().map { index, tab in
      buildTab(
        tab,
        displayIndex: index + 1,
        panes: panes.filter { $0.workspaceTabID == tab.id },
        layouts: layouts,
        warnings: &warnings
      )
    }
  }

  private func selectedTab(
    _ rawSelectedTabID: String?,
    tabs: [WorkspaceTabRecord],
    recordID: String? = nil,
    warnings: inout [SessionRestoreWarning]
  ) -> WorkspaceTabID? {
    if let selectedID = rawSelectedTabID.map({ WorkspaceTabID($0) }),
      tabs.contains(where: { $0.id == selectedID })
    {
      return selectedID
    }
    if rawSelectedTabID != nil {
      warn("selected_tab_missing", "Selected workspace tab was recovered", recordID, &warnings)
    }
    return tabs.first?.id
  }

  private func focusState(
    payload: SessionWorkspaceTabPayloadV2,
    paneRecords: [PaneContentRecord]
  ) -> WorkspaceTabFocusState {
    let validPaneIDs = Set(paneRecords.map(\.id))
    let validTerminalLikeIDs = Set(paneRecords.filter { $0.kind.isTerminalLike }.map(\.id))
    let history = payload.focusHistory.map { PaneContentID($0) }.reduce(into: [PaneContentID]()) {
      result, id in
      guard validPaneIDs.contains(id), !result.contains(id), result.count < 20 else {
        return
      }
      result.append(id)
    }
    let savedFocus: PaneContentID?
    if let rawFocusedID = payload.selectedPaneContentID {
      let focusedID = PaneContentID(rawFocusedID)
      savedFocus = validPaneIDs.contains(focusedID) ? focusedID : nil
    } else {
      savedFocus = nil
    }
    let savedTerminalFocus: PaneContentID?
    if let rawTerminalFocusID = payload.lastFocusedTerminalLikePaneContentID {
      let terminalFocusID = PaneContentID(rawTerminalFocusID)
      savedTerminalFocus = validTerminalLikeIDs.contains(terminalFocusID) ? terminalFocusID : nil
    } else {
      savedTerminalFocus = nil
    }
    let lastValidTerminalLikePaneID = paneRecords.reversed().first { $0.kind.isTerminalLike }?.id
    let terminalFocus = savedTerminalFocus ?? lastValidTerminalLikePaneID
    let focused = savedFocus ?? terminalFocus ?? paneRecords.first?.id
    return WorkspaceTabFocusState(
      selectedPaneContentID: focused,
      lastFocusedTerminalLikePaneContentID: terminalFocus,
      focusHistory: history
    )
  }

  private func restoredWindow(
    from window: DecodedSessionWindow?
  ) -> RestoredSessionWindow? {
    guard let window, let payload = window.payload else {
      return nil
    }
    return RestoredSessionWindow(
      id: window.id,
      frame: payload.windowFrame.map {
        CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
      },
      isMiniaturized: payload.isMiniaturized,
      isFullscreen: payload.isFullscreen
    )
  }

  private func tabFallbackTitle(displayIndex: Int) -> String {
    "Tab \(displayIndex)"
  }

  private func paneFallbackTitle(
    _ payload: SessionPanePayloadV1,
    displayIndex: Int,
    source: RestoredPaneSource
  ) -> String {
    guard source != .recovered else {
      return "Terminal \(displayIndex)"
    }
    return payload.lastProgramTitle
      ?? generatedFallbackTitle(
        payload.generatedTitle, defaultPrefix: "Terminal", displayIndex: displayIndex)
  }

  private func generatedFallbackTitle(
    _ title: String,
    defaultPrefix: String,
    displayIndex: Int
  ) -> String {
    isDefaultGeneratedTitle(title, prefix: defaultPrefix)
      ? "\(defaultPrefix) \(displayIndex)"
      : title
  }

  private func isDefaultGeneratedTitle(_ title: String, prefix: String) -> Bool {
    let parts = title.split(separator: " ")
    return parts.count == 2 && String(parts[0]) == prefix && Int(parts[1]) != nil
  }

  private func warn(
    _ code: String,
    _ message: String,
    _ recordID: String?,
    _ warnings: inout [SessionRestoreWarning]
  ) {
    warnings.append(SessionRestoreWarning(code: code, message: message, recordID: recordID))
  }
}

struct PlannedSessionTab {
  let record: WorkspaceTabRecord
  let warnings: [SessionRestoreWarning]
  let authoritativePaneIDs: Set<PaneContentID>
}

extension SessionRestorePlanner {
  /// Plans one tab from its rows, as `plan` would inside a whole session: view state is stripped
  /// and panes or layout the rows cannot supply are recovered with a warning. Nil when the tab
  /// row itself does not decode.
  func planTab(_ rows: SessionTabRows, displayIndex: Int) throws -> PlannedSessionTab? {
    let decoded = rowDecoder.decodeRows(try SessionViewStateRows.stripped(rows.snapshot))
    guard let tab = decoded.tabs.first else { return nil }
    var warnings = decoded.warnings
    let record = buildTab(
      tab, displayIndex: displayIndex,
      panes: decoded.panes.compactMap(restoredPane).filter { $0.workspaceTabID == tab.id },
      layouts: decoded.layouts, warnings: &warnings)
    return PlannedSessionTab(
      record: record, warnings: warnings,
      authoritativePaneIDs: Set(rows.panes.map { PaneContentID($0.id) }))
  }
}

private enum RestoredPaneSource {
  case restored
  case recovered
  case unavailable
}

private struct PlannedPane {
  var workspaceTabID: WorkspaceTabID
  var record: PaneContentRecord
  var payload: SessionPanePayloadV1
  var position: Int
  var source: RestoredPaneSource
}
