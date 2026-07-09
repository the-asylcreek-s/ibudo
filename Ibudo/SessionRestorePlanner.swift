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
      !rows.windows.isEmpty || !rows.workspaces.isEmpty || !rows.workspaceTabs.isEmpty
      || !rows.paneTabs.isEmpty
      || !rows.layoutSnapshots.isEmpty
    guard restoreOnStartup == .lastSession else {
      var plan = SessionRestorePlan.disabledPlan()
      plan.preservesExistingRowsOnFreshStartup = sawSessionRows
      return plan
    }

    var warnings: [SessionRestoreWarning] = []
    let window = decodeWindow(rows.windows, warnings: &warnings)
    let rowSelectedWorkspaceID = window?.rowSelectedWorkspaceID
    let workspaceRowsPresent = !rows.workspaces.isEmpty
    let workspaceDecode = decodeWorkspaces(rows.workspaces, warnings: &warnings)
    let tabs = decodeTabs(
      rows.workspaceTabs,
      workspaceValidation: workspaceRowsPresent
        ? .workspaceRows(workspaceDecode.validRowIDs) : .missingWorkspaceRows,
      warnings: &warnings
    )
    let tabIDs = Set(tabs.map { $0.id })
    let panes = decodePanes(rows.paneTabs, validTabIDs: tabIDs, warnings: &warnings)
    let layouts = decodeLayouts(rows.layoutSnapshots, validTabIDs: tabIDs, warnings: &warnings)

    if !sawSessionRows {
      return .defaultPlan(
        defaultTerminalCWD: defaultTerminalCWD, mode: .emptyDefault, warnings: warnings)
    }

    guard workspaceRowsPresent || !tabs.isEmpty || !rows.windows.isEmpty else {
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
      workspaceDecode.workspaces,
      tabs: tabs,
      panes: panes,
      layouts: layouts,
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
      fallbackTitle: tabFallbackTitle(displayIndex: displayIndex),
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

    let rowSelectedWorkspaceID = normalizeWorkspaceID(selectedRow.selectedWorkspaceID)
    guard let decodedPayload = decodeWindowPayload(selectedRow, warnings: &warnings) else {
      return PlannedWindow(
        id: selectedRow.id,
        payload: nil,
        rowSelectedWorkspaceID: rowSelectedWorkspaceID,
        payloadSelectedWorkspaceID: nil,
        legacySelectedWorkspaceTabID: nil
      )
    }
    return PlannedWindow(
      id: selectedRow.id,
      payload: decodedPayload.payload,
      rowSelectedWorkspaceID: rowSelectedWorkspaceID,
      payloadSelectedWorkspaceID: decodedPayload.payloadSelectedWorkspaceID,
      legacySelectedWorkspaceTabID: decodedPayload.legacySelectedWorkspaceTabID
    )
  }

  private func decodeWorkspaces(
    _ rows: [SessionWorkspaceRow],
    warnings: inout [SessionRestoreWarning]
  ) -> WorkspaceDecodeResult {
    var validRowIDs = Set<String>()
    var workspaces: [PlannedWorkspace] = []
    var workspaceIndexByID: [WorkspaceID: Int] = [:]
    for row in rows.sorted(by: { ordered($0.position, $0.id, $1.position, $1.id) }) {
      guard
        let payload = decode(
          SessionWorkspacePayloadV1.self, from: row.payload, recordID: row.id,
          warnings: &warnings)
      else {
        continue
      }
      guard payload.version == 1 else {
        warn("unsupported_version", "Unsupported workspace payload version", row.id, &warnings)
        continue
      }
      guard row.id == payload.workspaceID else {
        warn("workspace_id_mismatch", "Workspace row ID does not match payload", row.id, &warnings)
        continue
      }
      let id = normalizeWorkspaceID(row.id)
      let workspace = PlannedWorkspace(
        id: id, rowID: row.id, payload: payload, position: row.position)
      if let existingIndex = workspaceIndexByID[id] {
        let code =
          id == WorkspaceStore.defaultWorkspaceID
          ? "duplicate_base_workspace" : "duplicate_workspace"
        if id == WorkspaceStore.defaultWorkspaceID,
          !isCanonicalBaseRowID(workspaces[existingIndex].rowID),
          isCanonicalBaseRowID(row.id)
        {
          warn(code, "Duplicate workspace row pruned", workspaces[existingIndex].rowID, &warnings)
          validRowIDs.remove(workspaces[existingIndex].rowID)
          workspaces[existingIndex] = workspace
          validRowIDs.insert(row.id)
        } else {
          warn(code, "Duplicate workspace row pruned", row.id, &warnings)
        }
        continue
      }
      workspaceIndexByID[id] = workspaces.count
      validRowIDs.insert(row.id)
      workspaces.append(workspace)
    }
    return WorkspaceDecodeResult(
      workspaces: workspaces,
      validRowIDs: validRowIDs
    )
  }

  private func decodeTabs(
    _ rows: [SessionWorkspaceTabRow],
    workspaceValidation: WorkspaceTabValidation,
    warnings: inout [SessionRestoreWarning]
  ) -> [PlannedTab] {
    var seen = Set<WorkspaceTabID>()
    return rows.sorted { ordered($0.position, $0.id, $1.position, $1.id) }.compactMap { row in
      guard
        let decodedPayload = decodeWorkspaceTabPayload(row, warnings: &warnings)
      else {
        return nil
      }
      let payload = decodedPayload.payload
      guard row.id == payload.workspaceTabID else {
        warn("tab_id_mismatch", "Workspace tab row ID does not match payload", row.id, &warnings)
        return nil
      }
      let rowWorkspaceID = normalizeWorkspaceID(row.workspaceID)
      let payloadWorkspaceID = normalizeWorkspaceID(payload.workspaceID)
      guard rowWorkspaceID == payloadWorkspaceID else {
        warn(
          "tab_workspace_mismatch", "Workspace tab row workspace does not match payload", row.id,
          &warnings)
        return nil
      }
      if tabReferencesMissingWorkspace(
        row: row,
        payload: payload,
        payloadVersion: decodedPayload.version,
        workspaceValidation: workspaceValidation
      ) {
        warn(
          "tab_missing_workspace", "Workspace tab references a missing workspace", row.id, &warnings
        )
        return nil
      }
      let id = WorkspaceTabID(row.id)
      guard seen.insert(id).inserted else {
        warn("duplicate_tab", "Duplicate workspace tab row pruned", row.id, &warnings)
        return nil
      }
      return PlannedTab(
        id: id,
        workspaceID: payloadWorkspaceID,
        payload: payload,
        position: row.position
      )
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
      let paneID = PaneContentID(row.id)
      guard seen.insert(paneID).inserted else {
        warn("duplicate_pane", "Duplicate pane row pruned", row.id, &warnings)
        return nil
      }

      guard
        let pane = restoredPaneRecord(
          paneID: paneID,
          kind: kind,
          payload: payload,
          position: row.position,
          recordID: row.id,
          warnings: &warnings
        )
      else {
        return nil
      }
      return PlannedPane(
        workspaceTabID: tabID,
        record: pane.record,
        payload: payload,
        position: row.position,
        source: pane.isLaunchCandidate ? .restored : .unavailable
      )
    }
  }

  private func restoredPaneRecord(
    paneID: PaneContentID,
    kind: PaneKind,
    payload: SessionPanePayloadV1,
    position: Int,
    recordID: String,
    warnings: inout [SessionRestoreWarning]
  ) -> (record: PaneContentRecord, isLaunchCandidate: Bool)? {
    switch kind {
    case .terminal:
      guard var terminalContext = payload.terminalContext else {
        warn(
          "missing_terminal_context", "Terminal pane payload is missing terminal context",
          recordID, &warnings)
        return nil
      }
      terminalContext.requestedCWD = terminalContext.reportedCWD ?? terminalContext.requestedCWD
      terminalContext.reportedCWD = nil
      terminalContext.shellIntegrationStatus = .requested
      terminalContext.environmentOverrides = SessionEnvironmentSanitizer.sanitized(
        payload.sanitizedEnvironmentOverrides)
      return (
        PaneContentRecord(
          id: paneID,
          displayIndex: position,
          kind: .terminal,
          terminalContext: terminalContext,
          titleOverride: nil,
          fallbackTitle: payload.lastProgramTitle ?? payload.generatedTitle
        ),
        true
      )
    case .sshTerminal:
      let validation = restoredSSHTerminalContext(payload.sshTerminalContext)
      if validation.context == nil {
        warn(validation.warningCode, validation.warningMessage, recordID, &warnings)
      }
      return (
        PaneContentRecord(
          id: paneID,
          displayIndex: position,
          kind: .sshTerminal,
          sshTerminalContext: validation.context,
          titleOverride: nil,
          fallbackTitle: payload.lastProgramTitle ?? payload.generatedTitle
        ),
        validation.context != nil
      )
    case .filePreview:
      guard let filePreviewContext = payload.filePreviewContext else {
        warn(
          "missing_file_preview_context",
          "File preview pane payload is missing local preview context",
          recordID,
          &warnings
        )
        return nil
      }
      return (
        PaneContentRecord(
          id: paneID,
          displayIndex: position,
          kind: .filePreview,
          filePreviewContext: FilePreviewSessionContextSanitizer.sanitized(filePreviewContext),
          titleOverride: nil,
          fallbackTitle: payload.generatedTitle
        ),
        false
      )
    case .browser:
      let validation = restoredBrowserContext(
        payload.browserContext,
        decodeFailed: payload.browserContextDecodeFailed
      )
      if let warningCode = validation.warningCode,
        let warningMessage = validation.warningMessage
      {
        warn(warningCode, warningMessage, recordID, &warnings)
      }
      return (
        PaneContentRecord(
          id: paneID,
          displayIndex: position,
          kind: .browser,
          browserContext: validation.context,
          titleOverride: nil,
          fallbackTitle: payload.generatedTitle
        ),
        false
      )
    case .changes:
      guard let changesContext = payload.changesContext else {
        warn(
          "missing_changes_context",
          "Changes pane payload is missing captured repo context",
          recordID,
          &warnings
        )
        return nil
      }
      return (
        PaneContentRecord(
          id: paneID,
          displayIndex: position,
          kind: .changes,
          changesContext: changesContext,
          titleOverride: nil,
          fallbackTitle: payload.generatedTitle
        ),
        false
      )
    default:
      warn(
        "unsupported_pane_kind", "Pane kind is not restored in this version", recordID, &warnings)
      return nil
    }
  }

  private func restoredSSHTerminalContext(
    _ context: SSHTerminalPaneContext?
  ) -> (context: SSHTerminalPaneContext?, warningCode: String, warningMessage: String) {
    guard let context else {
      return (
        nil,
        "missing_ssh_terminal_context",
        "SSH terminal pane payload is missing SSH context"
      )
    }
    guard (try? SSHArgvBuilder().buildInvocation(for: context.hostIntent)) != nil else {
      return (
        nil,
        "invalid_ssh_terminal_context",
        "SSH terminal pane payload has invalid SSH context"
      )
    }
    return (
      SSHTerminalPaneContext(
        hostIntent: context.hostIntent,
        resolvedDisplayLabel: context.resolvedDisplayLabel,
        requestedRemoteCWD: context.requestedRemoteCWD,
        titleMetadata: context.titleMetadata,
        startupIntent: context.startupIntent
      ),
      "",
      ""
    )
  }

  private func restoredBrowserContext(
    _ payload: SessionBrowserPaneContextPayloadV1?,
    decodeFailed: Bool
  ) -> (
    context: BrowserPaneContext,
    warningCode: String?,
    warningMessage: String?
  ) {
    guard !decodeFailed else {
      return browserRestoreFailure(
        warningCode: "malformed_browser_context",
        warningMessage: "Browser pane payload has malformed browser context"
      )
    }

    guard let payload else {
      return browserRestoreFailure(
        warningCode: "missing_browser_context",
        warningMessage: "Browser pane payload is missing browser context"
      )
    }

    guard let currentURL = payload.currentURL else {
      return browserRestoreFailure(
        warningCode: "invalid_browser_context",
        warningMessage: "Browser pane payload is missing current URL"
      )
    }

    guard let rawProfileID = payload.profileID,
      let profileID = BrowserProfileID(rawValue: rawProfileID)
    else {
      return browserRestoreFailure(
        warningCode: "invalid_browser_context",
        warningMessage: "Browser pane payload has an invalid profile ID"
      )
    }

    let resolvedURL = BrowserURLPolicy.resolve(
      currentURL.absoluteString,
      isEmptyNewPane: currentURL.absoluteString == "about:blank"
    )
    let restoredCurrentURL: URL
    switch resolvedURL {
    case .embeddedLoad(let normalizedURL, _):
      restoredCurrentURL = normalizedURL
    case .emptyNewPane:
      restoredCurrentURL = currentURL
    case .externalHandoff, .denied:
      return browserRestoreFailure(
        warningCode: "unsupported_browser_url",
        warningMessage: "Browser pane payload has an unsupported current URL"
      )
    }

    return (
      BrowserPaneContext(
        currentURL: restoredCurrentURL,
        profileID: profileID,
        title: payload.title,
        lastCommittedURL: payload.lastCommittedURL
      ),
      nil,
      nil
    )
  }

  private func browserRestoreFailure(
    warningCode: String,
    warningMessage: String
  ) -> (
    context: BrowserPaneContext,
    warningCode: String?,
    warningMessage: String?
  ) {
    (
      BrowserPaneContext(
        profileID: BrowserProfileID(rawValue: "__restore_failure__")!,
        lastError: BrowserPaneError(code: warningCode, message: warningMessage)
      ),
      warningCode,
      warningMessage
    )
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
      sshTerminalContext: nil,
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

  private func recoveredTab(for workspaceID: WorkspaceID) -> PlannedTab {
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
    return PlannedTab(id: tabID, workspaceID: workspaceID, payload: payload, position: 1)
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

  private func recoveredBaseWorkspace() -> PlannedWorkspace {
    PlannedWorkspace(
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
    _ workspaces: [PlannedWorkspace],
    tabs: [PlannedTab],
    panes: [PlannedPane],
    layouts: [WorkspaceTabID: WorkspaceTabLayoutState],
    window: PlannedWindow?,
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
                layout: nil,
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
    orderedWorkspaces.sort { lhs, rhs in
      if lhs.id == WorkspaceStore.defaultWorkspaceID {
        return true
      }
      if rhs.id == WorkspaceStore.defaultWorkspaceID {
        return false
      }
      return ordered(lhs.position, lhs.rowID, rhs.position, rhs.rowID)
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
            layout: nil,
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
    window: PlannedWindow?,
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
    _ tabs: [PlannedTab],
    panes: [PlannedPane],
    layouts: [WorkspaceTabID: WorkspaceTabLayoutState],
    warnings: inout [SessionRestoreWarning]
  ) -> [WorkspaceTabRecord] {
    tabs.enumerated().map { index, tab in
      buildTab(
        tab,
        displayIndex: index + 1,
        panes: panes.filter { $0.workspaceTabID == tab.id },
        layout: layouts[tab.id],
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
    from window: PlannedWindow?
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

  private func decodeWindowPayload(
    _ row: SessionWindowRow,
    warnings: inout [SessionRestoreWarning]
  ) -> DecodedWindowPayload? {
    guard
      let version = decode(
        PayloadVersion.self,
        from: row.payload,
        recordID: row.id,
        warnings: &warnings
      )
    else {
      return nil
    }
    switch version.version {
    case 1:
      guard
        let payload = decode(
          SessionWindowPayloadV1.self, from: row.payload, recordID: row.id, warnings: &warnings)
      else {
        return nil
      }
      let workspaceID = normalizeWorkspaceID(payload.workspaceID)
      return DecodedWindowPayload(
        payload: SessionWindowPayloadV2(
          selectedWorkspaceID: workspaceID.rawValue,
          windowFrame: payload.windowFrame,
          isMiniaturized: payload.isMiniaturized,
          isFullscreen: payload.isFullscreen,
          updatedAt: payload.updatedAt
        ),
        payloadSelectedWorkspaceID: workspaceID,
        legacySelectedWorkspaceTabID: payload.selectedWorkspaceTabID
      )
    case 2:
      guard
        var payload = decode(
          SessionWindowPayloadV2.self, from: row.payload, recordID: row.id, warnings: &warnings)
      else {
        return nil
      }
      let selectedWorkspaceID = normalizeWorkspaceID(payload.selectedWorkspaceID)
      payload.selectedWorkspaceID = selectedWorkspaceID.rawValue
      let rowSelectedWorkspaceID = normalizeWorkspaceID(row.selectedWorkspaceID)
      if rowSelectedWorkspaceID != selectedWorkspaceID {
        warn(
          "window_selected_workspace_mismatch",
          "Window row selected workspace does not match payload",
          row.id,
          &warnings
        )
      }
      return DecodedWindowPayload(
        payload: payload,
        payloadSelectedWorkspaceID: selectedWorkspaceID,
        legacySelectedWorkspaceTabID: nil
      )
    default:
      warn("unsupported_version", "Unsupported window payload version", row.id, &warnings)
      return nil
    }
  }

  private func decodeWorkspaceTabPayload(
    _ row: SessionWorkspaceTabRow,
    warnings: inout [SessionRestoreWarning]
  ) -> DecodedWorkspaceTabPayload? {
    guard
      let version = decode(
        PayloadVersion.self,
        from: row.payload,
        recordID: row.id,
        warnings: &warnings
      )
    else {
      return nil
    }
    switch version.version {
    case 1:
      guard
        let payload = decode(
          SessionWorkspaceTabPayloadV1.self, from: row.payload, recordID: row.id,
          warnings: &warnings)
      else {
        return nil
      }
      return DecodedWorkspaceTabPayload(
        payload: SessionWorkspaceTabPayloadV2(
          payload,
          workspaceID: payload.workspaceID
        ),
        version: 1
      )
    case 2:
      guard
        let payload = decode(
          SessionWorkspaceTabPayloadV2.self, from: row.payload, recordID: row.id,
          warnings: &warnings)
      else {
        return nil
      }
      return DecodedWorkspaceTabPayload(payload: payload, version: 2)
    default:
      warn("unsupported_version", "Unsupported workspace tab payload version", row.id, &warnings)
      return nil
    }
  }

  private func tabReferencesMissingWorkspace(
    row: SessionWorkspaceTabRow,
    payload: SessionWorkspaceTabPayloadV2,
    payloadVersion: Int,
    workspaceValidation: WorkspaceTabValidation
  ) -> Bool {
    switch workspaceValidation {
    case .workspaceRows(let validWorkspaceRowIDs):
      return !validWorkspaceRowIDs.contains(row.workspaceID)
    case .missingWorkspaceRows:
      return !isLegacyBaseTab(row: row, payload: payload, payloadVersion: payloadVersion)
    }
  }

  private func isLegacyBaseTab(
    row: SessionWorkspaceTabRow,
    payload: SessionWorkspaceTabPayloadV2,
    payloadVersion: Int
  ) -> Bool {
    payloadVersion == 1
      && normalizeWorkspaceID(row.workspaceID) == WorkspaceStore.defaultWorkspaceID
      && normalizeWorkspaceID(payload.workspaceID) == WorkspaceStore.defaultWorkspaceID
  }

  private func normalizeWorkspaceID(_ rawValue: String) -> WorkspaceID {
    rawValue == "default" ? WorkspaceStore.defaultWorkspaceID : WorkspaceID(rawValue)
  }

  private func isCanonicalBaseRowID(_ rawValue: String) -> Bool {
    rawValue == WorkspaceStore.defaultWorkspaceID.rawValue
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
      if let text = try? container.decode(String.self) {
        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractionalFormatter.date(from: text) {
          return date
        }
        if let date = ISO8601DateFormatter().date(from: text) {
          return date
        }
      }
      return try Date(timeIntervalSince1970: container.decode(Double.self))
    }
    return decoder
  }
}

private struct PlannedWindow {
  var id: String
  var payload: SessionWindowPayloadV2?
  var rowSelectedWorkspaceID: WorkspaceID
  var payloadSelectedWorkspaceID: WorkspaceID?
  var legacySelectedWorkspaceTabID: String?
}

private struct DecodedWindowPayload {
  var payload: SessionWindowPayloadV2
  var payloadSelectedWorkspaceID: WorkspaceID
  var legacySelectedWorkspaceTabID: String?
}

private struct DecodedWorkspaceTabPayload {
  var payload: SessionWorkspaceTabPayloadV2
  var version: Int
}

private enum WorkspaceTabValidation {
  case workspaceRows(Set<String>)
  case missingWorkspaceRows
}

private struct WorkspaceDecodeResult {
  var workspaces: [PlannedWorkspace]
  var validRowIDs: Set<String>
}

private struct PlannedWorkspace {
  var id: WorkspaceID
  var rowID: String
  var payload: SessionWorkspacePayloadV1
  var position: Int
}

private struct PlannedTab {
  var id: WorkspaceTabID
  var workspaceID: WorkspaceID
  var payload: SessionWorkspaceTabPayloadV2
  var position: Int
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

private struct PayloadVersion: Decodable {
  var version: Int
}
