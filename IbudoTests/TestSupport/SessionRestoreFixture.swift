import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

enum SessionRestoreFixture {
  static let now = Date(timeIntervalSince1970: 1_700_000_000)
  static let workspaceID = WorkspaceID("workspace-main")
  static let baseWorkspaceID = WorkspaceID("base")
  static let windowID = "window-main"

  static func bootstrappedRows() throws -> SessionRowSnapshot {
    let tab = WorkspaceTabID("server-tab")
    let pane = PaneContentID("server-pane")
    return try rows(
      selectedTabID: tab, tabs: [tabPayload(id: tab, generatedTitle: "Tab 1", focusedPaneID: pane)],
      panes: [panePayload(id: pane, tabID: tab, generatedTitle: "Terminal 1")],
      layouts: [layoutPayload(tabID: tab, paneIDs: [pane], slotIDs: ["server-slot"])])
  }

  static func validTwoTabRows(
    tabPositions: [Int] = [1, 2],
    panePositions: [Int] = [1, 2],
    reportedCWD: String = "/repo"
  ) throws -> SessionRowSnapshot {
    let tabA = WorkspaceTabID("tab-a")
    let tabB = WorkspaceTabID("tab-b")
    let paneA = PaneContentID("pane-a")
    let paneB = PaneContentID("pane-b")
    let paneC = PaneContentID("pane-c")

    return try rows(
      selectedTabID: tabA,
      tabs: [
        tabPayload(
          id: tabA,
          generatedTitle: "Tab 10",
          focusedPaneID: paneA,
          lastFocusedTerminalLikePaneID: paneB,
          focusHistory: [paneA, paneB],
          sidebarState: RightSidebarTabState(
            activeMode: .git, isVisible: false, modeWidths: [.git: 320])
        ),
        tabPayload(id: tabB, generatedTitle: "Tab 20", focusedPaneID: paneC),
      ],
      tabPositions: tabPositions,
      panes: [
        panePayload(
          id: paneA,
          tabID: tabA,
          generatedTitle: "Terminal 7",
          terminalContext: terminalContext(requestedCWD: "/old", reportedCWD: reportedCWD)
        ),
        panePayload(
          id: paneB,
          tabID: tabA,
          generatedTitle: "Terminal 9",
          terminalContext: terminalContext(requestedCWD: "/other", reportedCWD: "/other")
        ),
        panePayload(id: paneC, tabID: tabB, generatedTitle: "Terminal 3"),
      ],
      panePositions: [
        paneA.rawValue: panePositions[0], paneB.rawValue: panePositions[1], paneC.rawValue: 1,
      ],
      layouts: [
        layoutPayload(
          tabID: tabA, paneIDs: [paneA, paneB], slotIDs: ["stable-slot-a", "stable-slot-b"]),
        layoutPayload(tabID: tabB, paneIDs: [paneC], slotIDs: ["stable-slot-c"]),
      ]
    )
  }

  static func rowsWithMissingPaneRecord() throws -> SessionRowSnapshot {
    let tabID = WorkspaceTabID("tab-a")
    let paneID = PaneContentID("pane-a")
    let missingPaneID = PaneContentID("pane-missing")

    return try rows(
      selectedTabID: tabID,
      tabs: [tabPayload(id: tabID, focusedPaneID: paneID, focusHistory: [paneID, missingPaneID])],
      panes: [panePayload(id: paneID, tabID: tabID)],
      layouts: [
        layoutPayload(
          tabID: tabID,
          paneIDs: [paneID, missingPaneID],
          slotIDs: ["slot-valid", "slot-missing"]
        )
      ]
    )
  }

  static func rows(
    selectedTabID: WorkspaceTabID? = WorkspaceTabID("tab-a"),
    selectedWorkspaceID: WorkspaceID = baseWorkspaceID,
    workspaceRows: [SessionWorkspaceRow]? = nil,
    tabs: [SessionWorkspaceTabPayloadV1],
    tabWorkspaceIDs: [WorkspaceID]? = nil,
    tabPositions: [Int]? = nil,
    panes: [SessionPanePayloadV1],
    panePositions: [String: Int] = [:],
    layouts: [SessionLayoutPayloadV1] = []
  ) throws -> SessionRowSnapshot {
    let window = SessionWindowRow(
      id: windowID,
      selectedWorkspaceID: selectedWorkspaceID.rawValue,
      payload: try json(
        SessionWindowPayloadV2(
          selectedWorkspaceID: selectedWorkspaceID.rawValue,
          windowFrame: SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 700),
          isMiniaturized: false,
          isFullscreen: true,
          updatedAt: now
        )
      ),
      updatedAt: now
    )

    let workspace = SessionWorkspaceRow(
      id: baseWorkspaceID.rawValue,
      windowID: windowID,
      position: 1,
      payload: try json(
        SessionWorkspacePayloadV1(
          workspaceID: baseWorkspaceID.rawValue,
          name: "base",
          isDefault: true,
          selectedWorkspaceTabID: selectedTabID?.rawValue,
          createdAt: now,
          updatedAt: now
        )
      ),
      updatedAt: now
    )

    let tabRows = try tabs.enumerated().map { index, payload in
      let tabWorkspaceID = tabWorkspaceIDs?[index] ?? baseWorkspaceID
      return SessionWorkspaceTabRow(
        id: payload.workspaceTabID,
        windowID: windowID,
        workspaceID: tabWorkspaceID.rawValue,
        position: tabPositions?[index] ?? index + 1,
        payload: try json(
          SessionWorkspaceTabPayloadV2(payload, workspaceID: tabWorkspaceID.rawValue)),
        updatedAt: now
      )
    }

    let paneRows = try panes.enumerated().map { index, payload in
      SessionPaneTabRow(
        id: payload.paneContentID,
        workspaceTabID: payload.workspaceTabID,
        position: panePositions[payload.paneContentID] ?? index + 1,
        kind: payload.kind,
        payload: try paneJSON(payload),
        updatedAt: now
      )
    }

    let layoutRows = try layouts.map { payload in
      SessionLayoutSnapshotRow(
        workspaceTabID: payload.workspaceTabID,
        layoutVersion: payload.version,
        payload: try json(payload),
        updatedAt: now
      )
    }

    return SessionRowSnapshot(
      windows: [window],
      workspaces: workspaceRows ?? [workspace],
      workspaceTabs: tabRows,
      paneTabs: paneRows,
      layoutSnapshots: layoutRows,
      updatedAt: now
    )
  }

  static func legacyFlatRows(
    selectedTabID: WorkspaceTabID? = WorkspaceTabID("tab-a"),
    tabs: [SessionWorkspaceTabPayloadV1],
    tabPositions: [Int]? = nil,
    panes: [SessionPanePayloadV1],
    panePositions: [String: Int] = [:],
    layouts: [SessionLayoutPayloadV1] = []
  ) throws -> SessionRowSnapshot {
    let window = SessionWindowRow(
      id: windowID,
      payload: try json(
        SessionWindowPayloadV1(
          workspaceID: "default",
          selectedWorkspaceTabID: selectedTabID?.rawValue,
          windowFrame: SessionWindowFramePayloadV1(x: 10, y: 20, width: 900, height: 700),
          isMiniaturized: false,
          isFullscreen: true,
          updatedAt: now
        )
      ),
      updatedAt: now
    )

    let tabRows = try tabs.enumerated().map { index, payload in
      SessionWorkspaceTabRow(
        id: payload.workspaceTabID,
        windowID: windowID,
        position: tabPositions?[index] ?? index + 1,
        payload: try json(legacyTabPayload(payload)),
        updatedAt: now
      )
    }

    let paneRows = try panes.enumerated().map { index, payload in
      SessionPaneTabRow(
        id: payload.paneContentID,
        workspaceTabID: payload.workspaceTabID,
        position: panePositions[payload.paneContentID] ?? index + 1,
        kind: payload.kind,
        payload: try json(payload),
        updatedAt: now
      )
    }

    let layoutRows = try layouts.map { payload in
      SessionLayoutSnapshotRow(
        workspaceTabID: payload.workspaceTabID,
        layoutVersion: payload.version,
        payload: try json(payload),
        updatedAt: now
      )
    }

    return SessionRowSnapshot(
      windows: [window],
      workspaceTabs: tabRows,
      paneTabs: paneRows,
      layoutSnapshots: layoutRows,
      updatedAt: now
    )
  }

  static func tabPayload(
    id: WorkspaceTabID,
    generatedTitle: String = "Tab 1",
    lastProgramTitle: String? = nil,
    focusedPaneID: PaneContentID? = nil,
    lastFocusedTerminalLikePaneID: PaneContentID? = nil,
    focusHistory: [PaneContentID] = [],
    sidebarState: RightSidebarTabState = RightSidebarTabState(),
    version: Int = 1
  ) -> SessionWorkspaceTabPayloadV1 {
    SessionWorkspaceTabPayloadV1(
      version: version,
      workspaceID: workspaceID.rawValue,
      workspaceTabID: id.rawValue,
      generatedTitle: generatedTitle,
      lastProgramTitle: lastProgramTitle,
      selectedPaneContentID: focusedPaneID?.rawValue,
      lastFocusedTerminalLikePaneContentID: lastFocusedTerminalLikePaneID?.rawValue,
      focusHistory: focusHistory.map(\.rawValue),
      sidebarState: SessionRightSidebarPayloadV1(sidebarState),
      createdAt: now,
      updatedAt: now
    )
  }

  static func workspaceRow(
    id: WorkspaceID = workspaceID,
    position: Int = 1,
    name: String = "Workspace Main",
    isDefault: Bool = false,
    selectedTabID: WorkspaceTabID? = WorkspaceTabID("tab-a"),
    payloadID: WorkspaceID? = nil
  ) throws -> SessionWorkspaceRow {
    let payloadWorkspaceID = payloadID ?? id
    return SessionWorkspaceRow(
      id: id.rawValue,
      windowID: windowID,
      position: position,
      payload: try json(
        SessionWorkspacePayloadV1(
          workspaceID: payloadWorkspaceID.rawValue,
          name: name,
          isDefault: isDefault,
          selectedWorkspaceTabID: selectedTabID?.rawValue,
          createdAt: now,
          updatedAt: now
        )
      ),
      updatedAt: now
    )
  }

  static func legacyTabPayload(_ payload: SessionWorkspaceTabPayloadV1)
    -> SessionWorkspaceTabPayloadV1
  {
    SessionWorkspaceTabPayloadV1(
      version: payload.version,
      workspaceID: "default",
      workspaceTabID: payload.workspaceTabID,
      generatedTitle: payload.generatedTitle,
      lastProgramTitle: payload.lastProgramTitle,
      selectedPaneContentID: payload.selectedPaneContentID,
      lastFocusedTerminalLikePaneContentID: payload.lastFocusedTerminalLikePaneContentID,
      focusHistory: payload.focusHistory,
      sidebarState: payload.sidebarState,
      createdAt: payload.createdAt,
      updatedAt: payload.updatedAt
    )
  }

  static func panePayload(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    kind: PaneKind = .terminal,
    generatedTitle: String = "Terminal 1",
    lastProgramTitle: String? = nil,
    terminalContext: TerminalPaneContext? = terminalContext(),
    sshTerminalContext: SSHTerminalPaneContext? = nil,
    filePreviewContext: FilePreviewPaneContext? = nil,
    browserContext: BrowserPaneContext? = nil,
    sanitizedEnvironmentOverrides: [String: String] = [:],
    version: Int = 1
  ) -> SessionPanePayloadV1 {
    SessionPanePayloadV1(
      version: version,
      workspaceTabID: tabID.rawValue,
      paneContentID: id.rawValue,
      kind: kind.rawValue,
      generatedTitle: generatedTitle,
      lastProgramTitle: lastProgramTitle,
      terminalContext: terminalContext,
      sshTerminalContext: sshTerminalContext,
      sanitizedEnvironmentOverrides: sanitizedEnvironmentOverrides,
      browserContext: browserContext.map(SessionBrowserPaneContextPayloadV1.init),
      filePreviewContext: filePreviewContext,
      diffContext: nil,
      capturedPanelContext: nil,
      createdAt: now,
      updatedAt: now
    )
  }

  static func layoutPayload(
    tabID: WorkspaceTabID,
    paneIDs: [PaneContentID],
    slotIDs: [String],
    version: Int = 1,
    layoutVersion: Int = 1
  ) -> SessionLayoutPayloadV1 {
    SessionLayoutPayloadV1(
      version: version,
      workspaceTabID: tabID.rawValue,
      layoutState: layoutState(paneIDs: paneIDs, slotIDs: slotIDs, version: layoutVersion)
    )
  }

  static func layoutState(
    paneIDs: [PaneContentID],
    slotIDs: [String],
    version: Int = 1
  ) -> WorkspaceTabLayoutState {
    let slots = zip(paneIDs, slotIDs).map { paneID, slotID in
      PaneSlotRecord(
        id: PaneSlotID(slotID),
        contentIDs: [paneID],
        selectedContentID: paneID,
        createdAt: now,
        updatedAt: now
      )
    }

    let root: SerializedSplitLayoutNode
    if slotIDs.count == 1 {
      root = .leaf(slotID: PaneSlotID(slotIDs[0]))
    } else {
      root = slotIDs.dropFirst().reduce(.leaf(slotID: PaneSlotID(slotIDs[0]))) { partial, slotID in
        .split(
          SerializedSplitLayoutBranch(
            id: "branch-\(slotID)",
            axis: .horizontal,
            ratio: 0.5,
            first: partial,
            second: .leaf(slotID: PaneSlotID(slotID))
          )
        )
      }
    }

    return WorkspaceTabLayoutState(
      version: version,
      root: root,
      selectedSlotID: slotIDs.first.map { PaneSlotID($0) },
      slotRecords: slots
    )
  }

  static func terminalContext(
    requestedCWD: String = "/repo",
    reportedCWD: String? = nil,
    environmentOverrides: [String: String] = [:],
    programTitle: String? = nil,
    terminalProfileID: String? = nil
  ) -> TerminalPaneContext {
    TerminalPaneContext(
      requestedCWD: requestedCWD,
      reportedCWD: reportedCWD,
      titleMetadata: TerminalTitleMetadata(programTitle: programTitle),
      shellIntegrationStatus: .injected,
      environmentOverrides: environmentOverrides,
      terminalProfileID: terminalProfileID
    )
  }

  static func sshTerminalContext(
    rawHost: String = "prod",
    requestedRemoteCWD: RemoteLocation? = RemoteLocation(
      authority: "prod",
      path: "/srv/app",
      trust: .requested
    ),
    reportedRemoteCWD: RemoteLocation? = nil,
    remoteCapabilitySessionID: String? = nil,
    remoteCapabilityState: SSHRemoteCapabilityState = .notStarted,
    processState: SSHProcessState = .notStarted,
    programTitle: String? = nil
  ) -> SSHTerminalPaneContext {
    SSHTerminalPaneContext(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: rawHost),
      requestedRemoteCWD: requestedRemoteCWD,
      reportedRemoteCWD: reportedRemoteCWD,
      remoteCapabilitySessionID: remoteCapabilitySessionID,
      remoteCapabilityState: remoteCapabilityState,
      processState: processState,
      titleMetadata: TerminalTitleMetadata(programTitle: programTitle)
    )
  }

  /// A pane row as the server writes it: the app never encodes `serverResource` or `connection`,
  /// so a context that carries them gets them added. A resource with no state is a live connection.
  static func paneJSON(_ payload: SessionPanePayloadV1) throws -> String {
    guard let context = payload.sshTerminalContext,
      context.serverResource != nil || context.connection != nil
    else { return try json(payload) }
    guard var object = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(payload)) as? [String: Any]
    else { throw CocoaError(.coderInvalidValue) }
    var ssh = object["sshTerminalContext"] as? [String: Any] ?? [:]
    if let resource = context.serverResource {
      ssh["serverResource"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(resource))
      let connection = context.connection ?? SSHConnectionRowState(state: .connected)
      ssh["connection"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(connection))
    }
    object["sshTerminalContext"] = ssh
    return String(
      decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
      as: UTF8.self)
  }

  /// The rows after the server wrote `resource` and `state` on one SSH pane row.
  static func settingConnection(
    _ rows: SessionRowSnapshot, paneID: String, resource: ServerSSHConnectionResource,
    state: SSHConnectionRowState
  ) throws -> SessionRowSnapshot {
    var rows = rows
    guard let index = rows.paneTabs.firstIndex(where: { $0.id == paneID }),
      var object = try JSONSerialization.jsonObject(
        with: Data(rows.paneTabs[index].payload.utf8)) as? [String: Any]
    else { throw CocoaError(.coderInvalidValue) }
    var ssh = object["sshTerminalContext"] as? [String: Any] ?? [:]
    ssh["serverResource"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(resource))
    ssh["connection"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state))
    object["sshTerminalContext"] = ssh
    let old = rows.paneTabs[index]
    rows.paneTabs[index] = SessionPaneTabRow(
      id: old.id, workspaceTabID: old.workspaceTabID, position: old.position, kind: old.kind,
      payload: String(
        decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
        as: UTF8.self),
      updatedAt: old.updatedAt)
    return rows
  }

  static func settingPaneTitle(
    _ title: String?, paneID: PaneContentID, in rows: SessionRowSnapshot
  ) throws -> SessionRowSnapshot {
    var rows = rows
    guard let index = rows.paneTabs.firstIndex(where: { $0.id == paneID.rawValue }),
      var object = try JSONSerialization.jsonObject(
        with: Data(rows.paneTabs[index].payload.utf8)) as? [String: Any]
    else { throw CocoaError(.coderInvalidValue) }
    object["titleOverride"] = title
    let old = rows.paneTabs[index]
    rows.paneTabs[index] = SessionPaneTabRow(
      id: old.id, workspaceTabID: old.workspaceTabID, position: old.position, kind: old.kind,
      payload: String(
        decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
        as: UTF8.self),
      updatedAt: old.updatedAt)
    return rows
  }

  static func json<T: Encodable>(_ value: T) throws -> String {
    let data = try JSONEncoder().encode(value)
    return String(decoding: data, as: UTF8.self)
  }
}
