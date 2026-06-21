import CoreGraphics
import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

@MainActor
struct SessionRestorePlanner {
  var defaultTerminalCWD: String
  var decoder: JSONDecoder

  init(defaultTerminalCWD: String, decoder: JSONDecoder = SessionRestorePlanner.makeDecoder()) {
    self.defaultTerminalCWD = defaultTerminalCWD
    self.decoder = decoder
  }

  func plan(
    from rows: SessionRowSnapshot,
    restoreOnStartup: IbudoConfig.RestoreOnStartup
  ) throws -> SessionRestorePlan {
    let sawSessionRows =
      !rows.windows.isEmpty || !rows.workspaceTabs.isEmpty || !rows.paneTabs.isEmpty
      || !rows.layoutSnapshots.isEmpty
    guard restoreOnStartup == .lastSession else {
      var plan = SessionRestorePlan.disabledPlan()
      plan.preservesExistingRowsOnFreshStartup = sawSessionRows
      return plan
    }

    var warnings: [SessionRestoreWarning] = []
    let window = decodeWindow(rows.windows, warnings: &warnings)
    let tabs = decodeTabs(rows.workspaceTabs, warnings: &warnings)
    let tabIDs = Set(tabs.map { $0.id })
    let panes = decodePanes(rows.paneTabs, validTabIDs: tabIDs, warnings: &warnings)
    let layouts = decodeLayouts(rows.layoutSnapshots, validTabIDs: tabIDs, warnings: &warnings)

    if !sawSessionRows {
      return .defaultPlan(
        defaultTerminalCWD: defaultTerminalCWD, mode: .emptyDefault, warnings: warnings)
    }

    guard !tabs.isEmpty else {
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

    let plannedTabs = tabs.enumerated().map { index, tab in
      buildTab(
        tab,
        displayIndex: index + 1,
        panes: panes.filter { $0.workspaceTabID == tab.id },
        layout: layouts[tab.id],
        warnings: &warnings
      )
    }

    guard !plannedTabs.isEmpty else {
      var plan = SessionRestorePlan.recoveredDefaultPlan(
        defaultTerminalCWD: defaultTerminalCWD,
        warnings: warnings
      )
      plan.preservesExistingRowsOnFreshStartup = sawSessionRows
      return plan
    }

    let selectedTab = selectedTab(window: window?.payload, tabs: plannedTabs)
    return SessionRestorePlan(
      mode: .restored,
      window: restoredWindow(from: window, selectedTabID: selectedTab.id),
      selectedTabID: selectedTab.id,
      tabs: plannedTabs,
      restoredTerminalPaneIDs:
        panes
        .filter { $0.source == RestoredPaneSource.restored }
        .map { $0.record.id },
      warnings: warnings,
      preservesExistingRowsOnFreshStartup: sawSessionRows
    )
  }

  private func buildTab(
    _ tab: PlannedTab,
    displayIndex: Int,
    panes originalPanes: [PlannedPane],
    layout: WorkspaceTabLayoutState?,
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
    let layoutState = validLayout(layout, tabID: tab.id, paneIDs: paneIDs, warnings: &warnings)
    let focusState = focusState(payload: tab.payload, paneRecords: paneRecords)

    return WorkspaceTabRecord(
      id: tab.id,
      displayIndex: displayIndex,
      userTitleOverride: nil,
      fallbackTitle: tabFallbackTitle(tab.payload, displayIndex: displayIndex),
      layoutState: layoutState,
      paneContents: paneRecords,
      sidebarState: tab.payload.sidebarState.runtimeState(),
      focusState: focusState,
      createdAt: tab.payload.createdAt,
      updatedAt: tab.payload.updatedAt
    )
  }

  private func decodeWindow(
    _ rows: [SessionWindowRow],
    warnings: inout [SessionRestoreWarning]
  ) -> PlannedWindow? {
    let orderedRows = rows.enumerated().sorted { lhs, rhs in
      lhs.element.id == rhs.element.id ? lhs.offset < rhs.offset : lhs.element.id < rhs.element.id
    }
    guard let selectedRow = orderedRows.first?.element else {
      return nil
    }

    for row in orderedRows.dropFirst().map(\.element) {
      warn("duplicate_window", "Duplicate window row pruned", row.id, &warnings)
    }

    guard
      let payload = decode(
        SessionWindowPayloadV1.self,
        from: selectedRow.payload,
        recordID: selectedRow.id,
        warnings: &warnings
      )
    else {
      return nil
    }
    guard payload.version == 1 else {
      warn("unsupported_version", "Unsupported window payload version", selectedRow.id, &warnings)
      return nil
    }
    return PlannedWindow(id: selectedRow.id, payload: payload)
  }

  private func decodeTabs(
    _ rows: [SessionWorkspaceTabRow],
    warnings: inout [SessionRestoreWarning]
  ) -> [PlannedTab] {
    var seen = Set<WorkspaceTabID>()
    return rows.sorted { ordered($0.position, $0.id, $1.position, $1.id) }.compactMap { row in
      guard
        let payload = decode(
          SessionWorkspaceTabPayloadV1.self, from: row.payload, recordID: row.id,
          warnings: &warnings)
      else {
        return nil
      }
      guard payload.version == 1 else {
        warn("unsupported_version", "Unsupported workspace tab payload version", row.id, &warnings)
        return nil
      }
      guard row.id == payload.workspaceTabID else {
        warn("tab_id_mismatch", "Workspace tab row ID does not match payload", row.id, &warnings)
        return nil
      }
      let id = WorkspaceTabID(row.id)
      guard seen.insert(id).inserted else {
        warn("duplicate_tab", "Duplicate workspace tab row pruned", row.id, &warnings)
        return nil
      }
      return PlannedTab(id: id, payload: payload, position: row.position)
    }
  }

  private func decodePanes(
    _ rows: [SessionPaneTabRow],
    validTabIDs: Set<WorkspaceTabID>,
    warnings: inout [SessionRestoreWarning]
  ) -> [PlannedPane] {
    var seen = Set<PaneContentID>()
    return rows.sorted { ordered($0.position, $0.id, $1.position, $1.id) }.compactMap { row in
      let tabID = WorkspaceTabID(row.workspaceTabID)
      guard validTabIDs.contains(tabID) else {
        warn("missing_tab", "Pane references a missing workspace tab", row.id, &warnings)
        return nil
      }
      guard
        let payload = decode(
          SessionPanePayloadV1.self, from: row.payload, recordID: row.id, warnings: &warnings)
      else {
        return nil
      }
      guard payload.version == 1 else {
        warn("unsupported_version", "Unsupported pane payload version", row.id, &warnings)
        return nil
      }
      guard row.id == payload.paneContentID else {
        warn("pane_id_mismatch", "Pane row ID does not match payload", row.id, &warnings)
        return nil
      }
      guard row.workspaceTabID == payload.workspaceTabID else {
        warn("pane_tab_mismatch", "Pane tab ID does not match payload", row.id, &warnings)
        return nil
      }
      guard row.kind == payload.kind else {
        warn("pane_kind_mismatch", "Pane kind does not match payload", row.id, &warnings)
        return nil
      }
      guard let kind = PaneKind(rawValue: row.kind) else {
        warn("unknown_pane_kind", "Unknown pane kind pruned", row.id, &warnings)
        return nil
      }
      guard kind == .terminal else {
        warn(
          "unsupported_pane_kind", "Pane kind is not restored in this version", row.id, &warnings)
        return nil
      }
      guard var terminalContext = payload.terminalContext else {
        warn(
          "missing_terminal_context", "Terminal pane payload is missing terminal context", row.id,
          &warnings)
        return nil
      }
      let paneID = PaneContentID(row.id)
      guard seen.insert(paneID).inserted else {
        warn("duplicate_pane", "Duplicate pane row pruned", row.id, &warnings)
        return nil
      }

      terminalContext.requestedCWD = terminalContext.reportedCWD ?? terminalContext.requestedCWD
      terminalContext.reportedCWD = nil
      terminalContext.shellIntegrationStatus = .requested
      terminalContext.environmentOverrides = [:]

      let record = PaneContentRecord(
        id: paneID,
        displayIndex: row.position,
        kind: .terminal,
        terminalContext: terminalContext,
        titleOverride: nil,
        fallbackTitle: payload.lastProgramTitle ?? payload.generatedTitle
      )
      return PlannedPane(
        workspaceTabID: tabID,
        record: record,
        payload: payload,
        position: row.position,
        source: .restored
      )
    }
  }

  private func decodeLayouts(
    _ rows: [SessionLayoutSnapshotRow],
    validTabIDs: Set<WorkspaceTabID>,
    warnings: inout [SessionRestoreWarning]
  ) -> [WorkspaceTabID: WorkspaceTabLayoutState] {
    var layouts: [WorkspaceTabID: WorkspaceTabLayoutState] = [:]
    for row in rows.sorted(by: {
      ordered($0.layoutVersion, $0.workspaceTabID, $1.layoutVersion, $1.workspaceTabID)
    }) {
      let tabID = WorkspaceTabID(row.workspaceTabID)
      guard validTabIDs.contains(tabID) else {
        warn(
          "layout_missing_tab", "Layout references a missing workspace tab", row.workspaceTabID,
          &warnings)
        continue
      }
      guard layouts[tabID] == nil else {
        warn("duplicate_layout", "Duplicate layout snapshot pruned", row.workspaceTabID, &warnings)
        continue
      }
      guard
        let payload = decode(
          SessionLayoutPayloadV1.self, from: row.payload, recordID: row.workspaceTabID,
          warnings: &warnings)
      else {
        continue
      }
      guard payload.version == 1 else {
        warn(
          "unsupported_version", "Unsupported layout payload version", row.workspaceTabID, &warnings
        )
        continue
      }
      guard row.workspaceTabID == payload.workspaceTabID else {
        warn(
          "layout_tab_mismatch", "Layout tab ID does not match payload", row.workspaceTabID,
          &warnings)
        continue
      }
      guard row.layoutVersion == payload.layoutState.version else {
        warn(
          "layout_version_mismatch", "Layout row version does not match payload",
          row.workspaceTabID, &warnings)
        continue
      }
      layouts[tabID] = payload.layoutState
    }
    return layouts
  }

  private func validLayout(
    _ layout: WorkspaceTabLayoutState?,
    tabID: WorkspaceTabID,
    paneIDs: [PaneContentID],
    warnings: inout [SessionRestoreWarning]
  ) -> WorkspaceTabLayoutState {
    if let layout {
      if layout.validationResult(contentIDs: Set(paneIDs)) == .valid {
        let layoutPaneIDs = Set(layout.slotRecords.flatMap(\.contentIDs))
        if layoutPaneIDs == Set(paneIDs) {
          return layout
        }
        warn(
          "layout_missing_panes", "Layout snapshot does not cover all restored panes",
          tabID.rawValue, &warnings)
      } else {
        warn("invalid_layout", "Layout snapshot is invalid", tabID.rawValue, &warnings)
      }
      return recoveredLayout(tabID: tabID, paneIDs: paneIDs)
    }
    warn("missing_layout", "Layout snapshot is missing", tabID.rawValue, &warnings)
    return recoveredLayout(tabID: tabID, paneIDs: paneIDs)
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
      sanitizedEnvironmentOverrides: [:],
      browserContext: nil,
      filePreviewContext: nil,
      changesContext: nil,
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

  private func focusState(
    payload: SessionWorkspaceTabPayloadV1,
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
    if let rawFocusedID = payload.focusedPaneContentID {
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
      focusedPaneContentID: focused,
      lastFocusedTerminalLikePaneContentID: terminalFocus,
      focusHistory: history
    )
  }

  private func selectedTab(
    window: SessionWindowPayloadV1?,
    tabs: [WorkspaceTabRecord]
  ) -> SelectedTabResolution {
    if let selectedID = window?.selectedWorkspaceTabID.map({ WorkspaceTabID($0) }),
      tabs.contains(where: { $0.id == selectedID })
    {
      return SelectedTabResolution(id: selectedID)
    }
    return SelectedTabResolution(id: tabs.first?.id)
  }

  private func restoredWindow(
    from window: PlannedWindow?,
    selectedTabID: WorkspaceTabID?
  ) -> RestoredSessionWindow? {
    guard let window, let selectedTabID else {
      return nil
    }
    return RestoredSessionWindow(
      id: window.id,
      selectedTabID: selectedTabID,
      frame: window.payload.windowFrame.map {
        CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height)
      },
      isMiniaturized: window.payload.isMiniaturized,
      isFullscreen: window.payload.isFullscreen
    )
  }

  private func tabFallbackTitle(_ payload: SessionWorkspaceTabPayloadV1, displayIndex: Int)
    -> String
  {
    payload.lastProgramTitle
      ?? generatedFallbackTitle(
        payload.generatedTitle, defaultPrefix: "Tab", displayIndex: displayIndex)
  }

  private func paneFallbackTitle(
    _ payload: SessionPanePayloadV1,
    displayIndex: Int,
    source: RestoredPaneSource
  ) -> String {
    guard source == .restored else {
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

  private func decode<T: Decodable>(
    _ type: T.Type,
    from payload: String,
    recordID: String,
    warnings: inout [SessionRestoreWarning]
  ) -> T? {
    do {
      return try decoder.decode(type, from: Data(payload.utf8))
    } catch {
      warn("invalid_json", "Payload JSON could not be decoded", recordID, &warnings)
      return nil
    }
  }

  private func warn(
    _ code: String,
    _ message: String,
    _ recordID: String?,
    _ warnings: inout [SessionRestoreWarning]
  ) {
    warnings.append(SessionRestoreWarning(code: code, message: message, recordID: recordID))
  }

  private func ordered(_ lhsPosition: Int, _ lhsID: String, _ rhsPosition: Int, _ rhsID: String)
    -> Bool
  {
    lhsPosition == rhsPosition ? lhsID < rhsID : lhsPosition < rhsPosition
  }

  private static func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let container = try decoder.singleValueContainer()
      if let text = try? container.decode(String.self),
        let date = ISO8601DateFormatter().date(from: text)
      {
        return date
      }
      return try Date(timeIntervalSince1970: container.decode(Double.self))
    }
    return decoder
  }
}

private struct PlannedWindow {
  var id: String
  var payload: SessionWindowPayloadV1
}

private struct PlannedTab {
  var id: WorkspaceTabID
  var payload: SessionWorkspaceTabPayloadV1
  var position: Int
}

private struct SelectedTabResolution {
  var id: WorkspaceTabID?
}

private enum RestoredPaneSource {
  case restored
  case recovered
}

private struct PlannedPane {
  var workspaceTabID: WorkspaceTabID
  var record: PaneContentRecord
  var payload: SessionPanePayloadV1
  var position: Int
  var source: RestoredPaneSource
}
