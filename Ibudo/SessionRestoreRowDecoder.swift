import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

@MainActor
struct SessionRestoreRowDecoder {
  private var decoder: JSONDecoder
  private let usesReportedCWDForRelaunch: Bool

  init(
    decoder: JSONDecoder = SessionRestoreRowDecoder.makeDecoder(),
    usesReportedCWDForRelaunch: Bool = true
  ) {
    self.decoder = decoder
    self.usesReportedCWDForRelaunch = usesReportedCWDForRelaunch
  }

  func decodeRows(_ rows: SessionRowSnapshot) -> DecodedSessionRows {
    var warnings: [SessionRestoreWarning] = []
    let window = decodeWindow(rows.windows, warnings: &warnings)
    let workspaceRowsPresent = !rows.workspaces.isEmpty
    let workspaceDecode = decodeWorkspaces(rows.workspaces, warnings: &warnings)
    let tabs = decodeTabs(
      rows.workspaceTabs,
      workspaceValidation: workspaceRowsPresent
        ? .workspaceRows(workspaceDecode.validRowIDs) : .missingWorkspaceRows,
      warnings: &warnings
    )
    let tabIDs = Set(tabs.map(\.id))
    let panes = decodePanes(rows.paneTabs, validTabIDs: tabIDs, warnings: &warnings)
    let layouts = decodeLayouts(
      rows.layoutSnapshots,
      validTabIDs: tabIDs,
      warnings: &warnings
    )
    return DecodedSessionRows(
      window: window,
      workspaces: workspaceDecode.workspaces,
      tabs: tabs,
      panes: panes,
      layouts: layouts,
      warnings: warnings
    )
  }
}

extension SessionRestoreRowDecoder {
  private func decodeWindow(
    _ rows: [SessionWindowRow],
    warnings: inout [SessionRestoreWarning]
  ) -> DecodedSessionWindow? {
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
      return DecodedSessionWindow(
        id: selectedRow.id,
        payload: nil,
        rowSelectedWorkspaceID: rowSelectedWorkspaceID,
        payloadSelectedWorkspaceID: nil,
        legacySelectedWorkspaceTabID: nil
      )
    }
    return DecodedSessionWindow(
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
    var workspaces: [DecodedSessionWorkspace] = []
    var workspaceIndexByID: [WorkspaceID: Int] = [:]
    for row in rows.sorted(by: { ordered($0.position, $0.id, $1.position, $1.id) }) {
      guard
        let payload = decode(
          SessionWorkspacePayloadV1.self,
          from: row.payload,
          recordID: row.id,
          warnings: &warnings
        )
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
      let workspace = DecodedSessionWorkspace(
        id: id,
        rowID: row.id,
        payload: payload,
        position: row.position
      )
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
    workspaces.sort { lhs, rhs in
      if lhs.id == WorkspaceStore.defaultWorkspaceID {
        return true
      }
      if rhs.id == WorkspaceStore.defaultWorkspaceID {
        return false
      }
      return ordered(lhs.position, lhs.rowID, rhs.position, rhs.rowID)
    }
    return WorkspaceDecodeResult(workspaces: workspaces, validRowIDs: validRowIDs)
  }

  private func decodeTabs(
    _ rows: [SessionWorkspaceTabRow],
    workspaceValidation: WorkspaceTabValidation,
    warnings: inout [SessionRestoreWarning]
  ) -> [DecodedSessionTab] {
    var seen = Set<WorkspaceTabID>()
    return rows.sorted { ordered($0.position, $0.id, $1.position, $1.id) }.compactMap { row in
      guard let decodedPayload = decodeWorkspaceTabPayload(row, warnings: &warnings) else {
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
          "tab_workspace_mismatch",
          "Workspace tab row workspace does not match payload",
          row.id,
          &warnings
        )
        return nil
      }
      if tabReferencesMissingWorkspace(
        row: row,
        payload: payload,
        payloadVersion: decodedPayload.version,
        workspaceValidation: workspaceValidation
      ) {
        warn(
          "tab_missing_workspace",
          "Workspace tab references a missing workspace",
          row.id,
          &warnings
        )
        return nil
      }
      let id = WorkspaceTabID(row.id)
      guard seen.insert(id).inserted else {
        warn("duplicate_tab", "Duplicate workspace tab row pruned", row.id, &warnings)
        return nil
      }
      return DecodedSessionTab(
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
  ) -> [DecodedSessionPane] {
    var seen = Set<PaneContentID>()
    return rows.sorted { ordered($0.position, $0.id, $1.position, $1.id) }.compactMap { row in
      let tabID = WorkspaceTabID(row.workspaceTabID)
      guard validTabIDs.contains(tabID) else {
        warn("missing_tab", "Pane references a missing workspace tab", row.id, &warnings)
        return nil
      }
      guard
        let payload = decode(
          SessionPanePayloadV1.self,
          from: row.payload,
          recordID: row.id,
          warnings: &warnings
        )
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
      let context = decodedPaneContext(
        kind: kind, payload: payload, recordID: row.id, warnings: &warnings)
      return DecodedSessionPane(
        workspaceTabID: tabID,
        id: paneID,
        kind: kind,
        payload: payload,
        position: row.position,
        context: context
      )
    }
  }

  private func decodedPaneContext(
    kind: PaneKind,
    payload: SessionPanePayloadV1,
    recordID: String,
    warnings: inout [SessionRestoreWarning]
  ) -> DecodedSessionPaneContext {
    switch kind {
    case .terminal:
      guard var context = payload.terminalContext else {
        warn(
          "missing_terminal_context",
          "Terminal pane payload is missing terminal context",
          recordID,
          &warnings
        )
        return .terminal(nil)
      }
      if usesReportedCWDForRelaunch {
        context.requestedCWD = context.reportedCWD ?? context.requestedCWD
        context.reportedCWD = nil
      }
      context.shellIntegrationStatus = .requested
      context.environmentOverrides = SessionEnvironmentSanitizer.sanitized(
        payload.sanitizedEnvironmentOverrides
      )
      return .terminal(context)
    case .sshTerminal:
      let context = restoredSSHTerminalContext(payload.sshTerminalContext)
      if context == nil {
        let code =
          payload.sshTerminalContext == nil && !payload.sshTerminalContextDecodeFailed
          ? "missing_ssh_terminal_context" : "invalid_ssh_terminal_context"
        let message =
          payload.sshTerminalContext == nil && !payload.sshTerminalContextDecodeFailed
          ? "SSH terminal pane payload is missing SSH context"
          : "SSH terminal pane payload has invalid SSH context"
        warn(code, message, recordID, &warnings)
      }
      return .sshTerminal(context)
    case .filePreview:
      guard let context = payload.filePreviewContext else {
        warn(
          "missing_file_preview_context",
          "File preview pane payload is missing local preview context",
          recordID,
          &warnings
        )
        return .filePreview(nil)
      }
      return .filePreview(FilePreviewSessionContextSanitizer.sanitized(context))
    case .browser:
      let result = restoredBrowserContext(
        payload.browserContext,
        decodeFailed: payload.browserContextDecodeFailed
      )
      if case .failure(let code, let message) = result {
        warn(code, message, recordID, &warnings)
      }
      return .browser(result)
    case .changes:
      guard let context = payload.changesContext else {
        warn(
          "missing_changes_context",
          "Changes pane payload is missing captured repo context",
          recordID,
          &warnings
        )
        return .changes(nil)
      }
      return .changes(context)
    default:
      warn(
        "unsupported_pane_kind",
        "Pane kind is not restored in this version",
        recordID,
        &warnings
      )
      return .unsupported
    }
  }

  private func restoredSSHTerminalContext(
    _ context: SSHTerminalPaneContext?
  ) -> SSHTerminalPaneContext? {
    guard let context else { return nil }
    if let pending = context.pendingServerConnection {
      guard !pending.owner.serverID.isEmpty, !pending.owner.epoch.isEmpty,
        UUID(uuidString: pending.operationID) != nil,
        context.serverResource == nil
      else { return nil }
    }
    if let resource = context.serverResource {
      guard !resource.owner.serverID.isEmpty, !resource.owner.epoch.isEmpty,
        UUID(uuidString: resource.connectionID) != nil,
        UUID(uuidString: resource.generation) != nil,
        resource.terminalID == "ssh-\(resource.connectionID)",
        case .profile(let profileID, let revision, _) = context.launchIdentity,
        UUID(uuidString: resource.profileID) == profileID,
        resource.profileRevision == revision.rawValue
      else { return nil }
    } else if context.pendingServerConnection == nil,
      (try? SSHArgvBuilder().buildInvocation(for: context.launchIdentity)) == nil
    {
      return nil
    }
    return SessionSSHTerminalContextSanitizer.sanitized(context)
  }

  private func restoredBrowserContext(
    _ payload: SessionBrowserPaneContextPayloadV1?,
    decodeFailed: Bool
  ) -> DecodedSessionBrowserContext {
    guard !decodeFailed else {
      return .failure(
        code: "malformed_browser_context",
        message: "Browser pane payload has malformed browser context"
      )
    }
    guard let payload else {
      return .failure(
        code: "missing_browser_context",
        message: "Browser pane payload is missing browser context"
      )
    }
    guard !payload.droppedCurrentURL else {
      return .failure(
        code: "invalid_browser_context",
        message: "Browser pane payload is missing current URL"
      )
    }
    guard let rawProfileID = payload.profileID,
      let profileID = BrowserProfileID(rawValue: rawProfileID)
    else {
      return .failure(
        code: "invalid_browser_context",
        message: "Browser pane payload has an invalid profile ID"
      )
    }
    guard let currentURL = payload.currentURL else {
      return .restored(
        BrowserPaneContext(
          profileID: profileID,
          title: payload.title,
          lastCommittedURL: payload.lastCommittedURL
        )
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
      return .failure(
        code: "unsupported_browser_url",
        message: "Browser pane payload has an unsupported current URL"
      )
    }
    return .restored(
      BrowserPaneContext(
        currentURL: restoredCurrentURL,
        profileID: profileID,
        title: payload.title,
        lastCommittedURL: payload.lastCommittedURL
      )
    )
  }

  private func decodeLayouts(
    _ rows: [SessionLayoutSnapshotRow],
    validTabIDs: Set<WorkspaceTabID>,
    warnings: inout [SessionRestoreWarning]
  ) -> DecodedSessionLayouts {
    var layouts: [WorkspaceTabID: WorkspaceTabLayoutState] = [:]
    for row in rows.sorted(by: {
      ordered($0.layoutVersion, $0.workspaceTabID, $1.layoutVersion, $1.workspaceTabID)
    }) {
      let tabID = WorkspaceTabID(row.workspaceTabID)
      guard validTabIDs.contains(tabID) else {
        warn(
          "layout_missing_tab",
          "Layout references a missing workspace tab",
          row.workspaceTabID,
          &warnings
        )
        continue
      }
      guard layouts[tabID] == nil else {
        warn("duplicate_layout", "Duplicate layout snapshot pruned", row.workspaceTabID, &warnings)
        continue
      }
      guard
        let payload = decode(
          SessionLayoutPayloadV1.self,
          from: row.payload,
          recordID: row.workspaceTabID,
          warnings: &warnings
        )
      else {
        continue
      }
      guard payload.version == 1 else {
        warn(
          "unsupported_version",
          "Unsupported layout payload version",
          row.workspaceTabID,
          &warnings
        )
        continue
      }
      guard row.workspaceTabID == payload.workspaceTabID else {
        warn(
          "layout_tab_mismatch",
          "Layout tab ID does not match payload",
          row.workspaceTabID,
          &warnings
        )
        continue
      }
      guard row.layoutVersion == payload.layoutState.version else {
        warn(
          "layout_version_mismatch",
          "Layout row version does not match payload",
          row.workspaceTabID,
          &warnings
        )
        continue
      }
      layouts[tabID] = payload.layoutState
    }
    return DecodedSessionLayouts(states: layouts)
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
          SessionWindowPayloadV1.self,
          from: row.payload,
          recordID: row.id,
          warnings: &warnings
        )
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
          SessionWindowPayloadV2.self,
          from: row.payload,
          recordID: row.id,
          warnings: &warnings
        )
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
          SessionWorkspaceTabPayloadV1.self,
          from: row.payload,
          recordID: row.id,
          warnings: &warnings
        )
      else {
        return nil
      }
      return DecodedWorkspaceTabPayload(
        payload: SessionWorkspaceTabPayloadV2(payload, workspaceID: payload.workspaceID),
        version: 1
      )
    case 2:
      guard
        let payload = decode(
          SessionWorkspaceTabPayloadV2.self,
          from: row.payload,
          recordID: row.id,
          warnings: &warnings
        )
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

}

extension SessionRestoreRowDecoder {
  static func makeDecoder() -> JSONDecoder {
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

struct DecodedSessionRows {
  let window: DecodedSessionWindow?
  let workspaces: [DecodedSessionWorkspace]
  let tabs: [DecodedSessionTab]
  let panes: [DecodedSessionPane]
  let layouts: DecodedSessionLayouts
  let warnings: [SessionRestoreWarning]
}

struct DecodedSessionWindow {
  let id: String
  let payload: SessionWindowPayloadV2?
  let rowSelectedWorkspaceID: WorkspaceID
  let payloadSelectedWorkspaceID: WorkspaceID?
  let legacySelectedWorkspaceTabID: String?
}

struct DecodedSessionWorkspace {
  let id: WorkspaceID
  let rowID: String
  let payload: SessionWorkspacePayloadV1
  let position: Int
}

struct DecodedSessionTab {
  let id: WorkspaceTabID
  let workspaceID: WorkspaceID
  let payload: SessionWorkspaceTabPayloadV2
  let position: Int
}

struct DecodedSessionPane {
  let workspaceTabID: WorkspaceTabID
  let id: PaneContentID
  let kind: PaneKind
  let payload: SessionPanePayloadV1
  let position: Int
  let context: DecodedSessionPaneContext
}

enum DecodedSessionPaneContext {
  case terminal(TerminalPaneContext?)
  case sshTerminal(SSHTerminalPaneContext?)
  case filePreview(FilePreviewPaneContext?)
  case browser(DecodedSessionBrowserContext)
  case changes(ChangesPaneContext?)
  case unsupported
}

enum DecodedSessionBrowserContext {
  case restored(BrowserPaneContext)
  case failure(code: String, message: String)
}

struct DecodedSessionLayouts {
  fileprivate let states: [WorkspaceTabID: WorkspaceTabLayoutState]

  func resolve(
    tabID: WorkspaceTabID,
    paneIDs: [PaneContentID]
  ) -> DecodedSessionLayoutResolution {
    guard let layout = states[tabID] else {
      return .recovery(
        warning: SessionRestoreWarning(
          code: "missing_layout",
          message: "Layout snapshot is missing",
          recordID: tabID.rawValue
        )
      )
    }
    guard layout.validationResult(contentIDs: Set(paneIDs)) == .valid else {
      return .recovery(
        warning: SessionRestoreWarning(
          code: "invalid_layout",
          message: "Layout snapshot is invalid",
          recordID: tabID.rawValue
        )
      )
    }
    let layoutPaneIDs = Set(layout.slotRecords.flatMap(\.contentIDs))
    guard layoutPaneIDs == Set(paneIDs) else {
      return .recovery(
        warning: SessionRestoreWarning(
          code: "layout_missing_panes",
          message: "Layout snapshot does not cover all restored panes",
          recordID: tabID.rawValue
        )
      )
    }
    return .restored(layout)
  }
}

enum DecodedSessionLayoutResolution {
  case restored(WorkspaceTabLayoutState)
  case recovery(warning: SessionRestoreWarning)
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
  var workspaces: [DecodedSessionWorkspace]
  var validRowIDs: Set<String>
}

private struct PayloadVersion: Decodable {
  var version: Int
}
