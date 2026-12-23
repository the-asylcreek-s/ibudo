import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

struct SessionSnapshotProjection {
  private let encoder: JSONEncoder

  init(encoder: JSONEncoder = SessionSnapshotProjection.makeEncoder()) {
    self.encoder = encoder
  }

  @MainActor
  func snapshot(
    from workspaceStore: WorkspaceStore,
    selectedWindowID: String,
    windowMetadata: SessionWindowMetadata? = nil,
    now: Date
  ) throws -> SessionRowSnapshot {
    try snapshot(
      from: workspaceStore.workspaces,
      selectedWorkspaceID: workspaceStore.selectedWorkspaceID,
      selectedWindowID: selectedWindowID,
      windowMetadata: windowMetadata,
      now: now
    )
  }

  @MainActor
  func snapshot(
    from store: WorkspaceTabStore,
    selectedWindowID: String,
    windowMetadata: SessionWindowMetadata? = nil,
    now: Date
  ) throws -> SessionRowSnapshot {
    let workspaceID = WorkspaceStore.defaultWorkspaceID
    let workspace = WorkspaceRecord(
      id: workspaceID,
      displayIndex: 1,
      name: "base",
      isDefault: true,
      tabStore: store,
      createdAt: now,
      updatedAt: now
    )
    return try snapshot(
      from: [workspace],
      selectedWorkspaceID: workspaceID,
      selectedWindowID: selectedWindowID,
      windowMetadata: windowMetadata,
      now: now
    )
  }

  @MainActor
  private func snapshot(
    from workspaces: [WorkspaceRecord],
    selectedWorkspaceID: WorkspaceID,
    selectedWindowID: String,
    windowMetadata: SessionWindowMetadata?,
    now: Date
  ) throws -> SessionRowSnapshot {
    let windowPayload = try encode(
      SessionWindowPayloadV2(
        selectedWorkspaceID: selectedWorkspaceID.rawValue,
        windowFrame: windowMetadata?.frame,
        isMiniaturized: windowMetadata?.isMiniaturized ?? false,
        isFullscreen: windowMetadata?.isFullscreen ?? false,
        updatedAt: now
      )
    )
    let workspaceRows = try workspaces.enumerated().map { position, workspace in
      SessionWorkspaceRow(
        id: workspace.id.rawValue,
        windowID: selectedWindowID,
        position: position + 1,
        payload: try encode(
          SessionWorkspacePayloadV1(
            workspaceID: workspace.id.rawValue,
            name: workspace.name,
            isDefault: workspace.isDefault,
            selectedWorkspaceTabID: workspace.tabStore.selectedTabID.rawValue,
            createdAt: workspace.createdAt,
            updatedAt: workspace.updatedAt
          )
        ),
        updatedAt: now
      )
    }
    let tabs = try workspaces.flatMap { workspace in
      try workspace.tabStore.tabs.enumerated().map { position, tab in
        SessionWorkspaceTabRow(
          id: tab.id.rawValue,
          windowID: selectedWindowID,
          workspaceID: workspace.id.rawValue,
          position: position,
          payload: try encode(
            SessionWorkspaceTabPayloadV2(
              SessionWorkspaceTabPayloadV1(tab: tab),
              workspaceID: workspace.id.rawValue
            )
          ),
          updatedAt: now
        )
      }
    }
    let panes: [SessionPaneTabRow] = try workspaces.flatMap { workspace in
      try workspace.tabStore.tabs.flatMap { tab -> [SessionPaneTabRow] in
        let paneByID = Dictionary(uniqueKeysWithValues: tab.paneContents.map { ($0.id, $0) })
        let layoutState = projectedLayoutState(from: tab.layoutState)
        let slotByID = Dictionary(
          uniqueKeysWithValues: layoutState.slotRecords.map { ($0.id, $0) })
        let orderedPaneIDs = layoutState.root.leafSlotIDs.flatMap { slotID in
          slotByID[slotID]?.contentIDs ?? []
        }
        return try orderedPaneIDs.enumerated().compactMap { position, paneID in
          guard let pane = paneByID[paneID] else {
            return nil
          }
          return SessionPaneTabRow(
            id: pane.id.rawValue,
            workspaceTabID: tab.id.rawValue,
            position: position,
            kind: pane.kind.rawValue,
            payload: try encode(SessionPanePayloadV1(tabID: tab.id, pane: pane)),
            updatedAt: now
          )
        }
      }
    }
    let layouts = try workspaces.flatMap { workspace in
      try workspace.tabStore.tabs.map { tab in
        let layoutState = projectedLayoutState(from: tab.layoutState)
        return SessionLayoutSnapshotRow(
          workspaceTabID: tab.id.rawValue,
          layoutVersion: layoutState.version,
          payload: try encode(
            SessionLayoutPayloadV1(
              version: 1,
              workspaceTabID: tab.id.rawValue,
              layoutState: layoutState
            )
          ),
          updatedAt: now
        )
      }
    }
    return SessionRowSnapshot(
      windows: [
        SessionWindowRow(
          id: selectedWindowID,
          selectedWorkspaceID: selectedWorkspaceID.rawValue,
          payload: windowPayload,
          updatedAt: now
        )
      ],
      workspaces: workspaceRows,
      workspaceTabs: tabs,
      paneTabs: panes,
      layoutSnapshots: layouts,
      updatedAt: now
    )
  }

  /// The per-Mac view state of the live store, read straight from it. This is what
  /// `SessionViewStateRows.extract(snapshot(...))` returns, without encoding every row to JSON
  /// and decoding it again: the same panes are visible, the same layouts and browser pages
  /// restore, and the layout timestamp keeps the whole-second precision the rows give it.
  @MainActor
  func viewState(
    from workspaceStore: WorkspaceStore,
    selectedWindowID: String,
    windowMetadata: SessionWindowMetadata? = nil
  ) -> SessionViewState {
    let baseID = WorkspaceStore.defaultWorkspaceID.rawValue
    func normalized(_ id: String) -> String { id == "default" ? baseID : id }

    var result = SessionViewState()
    let workspaceIDs = Set(workspaceStore.workspaces.map { normalized($0.id.rawValue) })
      .union([baseID])
    let selected = normalized(workspaceStore.selectedWorkspaceID.rawValue)
    result.windows[selectedWindowID] = SessionViewState.Window(
      selectedWorkspaceID: workspaceIDs.contains(selected) ? selected : nil,
      legacySelectedTabID: nil,
      frame: windowMetadata?.frame,
      isMiniaturized: windowMetadata?.isMiniaturized ?? false,
      isFullscreen: windowMetadata?.isFullscreen ?? false)

    for workspace in workspaceStore.workspaces {
      let workspaceID = normalized(workspace.id.rawValue)
      result.workspaces[workspaceID] = SessionViewState.Workspace(
        windowID: selectedWindowID, selectedTabID: workspace.tabStore.selectedTabID.rawValue)
      for tab in workspace.tabStore.tabs {
        addViewState(of: tab, workspaceID: workspaceID, windowID: selectedWindowID, to: &result)
      }
    }
    // The window names the base workspace's tab too, for installs that predate workspace rows.
    result.windows[selectedWindowID]?.legacySelectedTabID = result.workspaces[baseID]?.selectedTabID
    return result
  }

  @MainActor
  private func addViewState(
    of tab: WorkspaceTabRecord, workspaceID: String, windowID: String,
    to result: inout SessionViewState
  ) {
    let tabID = tab.id.rawValue
    let payload = SessionWorkspaceTabPayloadV1(tab: tab)
    result.tabs[tabID] = SessionViewState.Tab(
      windowID: windowID, workspaceID: workspaceID, selectedPaneID: payload.selectedPaneContentID,
      lastTerminalPaneID: payload.lastFocusedTerminalLikePaneContentID,
      focusHistory: payload.focusHistory, lastProgramTitle: payload.lastProgramTitle,
      sidebar: payload.sidebarState)

    let layoutState = projectedLayoutState(from: tab.layoutState)
    let paneByID = Dictionary(tab.paneContents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let slotByID = Dictionary(
      layoutState.slotRecords.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var panes: [PaneContentRecord] = []
    for slotID in layoutState.root.leafSlotIDs {
      for paneID in slotByID[slotID]?.contentIDs ?? [] {
        if let pane = paneByID[paneID], PaneKind(persistedRawValue: pane.kind.rawValue) != nil {
          panes.append(pane)
        }
      }
    }

    let paneIDs = Set(panes.map(\.id))
    if layoutState.validationResult(contentIDs: paneIDs) == .valid,
      Set(layoutState.slotRecords.flatMap(\.contentIDs)) == paneIDs
    {
      result.layouts[tabID] = SessionViewState.Layout(
        selectedSlotID: layoutState.selectedSlotID?.rawValue,
        geometry: layoutState.lastGeometrySnapshot.map {
          LayoutGeometrySnapshot(
            frames: $0.frames,
            capturedAt: Date(timeIntervalSince1970: $0.capturedAt.timeIntervalSince1970.rounded(.down)))
        },
        selectedContentBySlot: Dictionary(
          layoutState.slotRecords.compactMap { slot in
            slot.selectedContentID.map { (slot.id.rawValue, $0.rawValue) }
          }, uniquingKeysWith: { first, _ in first }))
    }

    for pane in panes {
      let paneID = pane.id.rawValue
      switch pane.kind {
      case .filePreview:
        if let context = pane.filePreviewContext {
          result.previews[paneID] = SessionViewState.Preview(
            tabID: tabID, scroll: context.scroll, selection: context.selection)
        }
      case .diff:
        if let context = pane.diffContext {
          result.diffPanes[paneID] = SessionViewState.DiffPane(
            tabID: tabID, selectedFile: context.selectedFile, displayMode: context.displayMode,
            fileRail: context.fileRailState, renderer: context.rendererRestoreState)
        }
      case .browser:
        if let browser = pane.browserContext,
          case .restored(let context) = SessionRestoreRowDecoder.restoredBrowserContext(
            SessionBrowserPaneContextPayloadV1(browser), decodeFailed: false),
          let url = context.currentURL
        {
          result.browsers[paneID] = SessionViewState.Browser(
            tabID: tabID, url: url, sshPaneID: context.sshPaneID?.rawValue ?? "")
        }
      default:
        break
      }
    }
  }

  private func projectedLayoutState(from layoutState: WorkspaceTabLayoutState)
    -> WorkspaceTabLayoutState
  {
    let visibleSlotIDs = layoutState.root.leafSlotIDs
    let visibleSlotIDSet = Set(visibleSlotIDs)
    let slotByID = Dictionary(uniqueKeysWithValues: layoutState.slotRecords.map { ($0.id, $0) })
    let visibleSlots = visibleSlotIDs.compactMap { slotByID[$0] }
    let selectedSlotID =
      layoutState.selectedSlotID.flatMap { visibleSlotIDSet.contains($0) ? $0 : nil }
      ?? visibleSlotIDs.first
    let lastGeometrySnapshot = layoutState.lastGeometrySnapshot.map { snapshot in
      LayoutGeometrySnapshot(
        frames: snapshot.frames.filter { visibleSlotIDSet.contains($0.slotID) },
        capturedAt: snapshot.capturedAt
      )
    }

    return WorkspaceTabLayoutState(
      version: layoutState.version,
      root: layoutState.root,
      selectedSlotID: selectedSlotID,
      slotRecords: visibleSlots,
      lastGeometrySnapshot: lastGeometrySnapshot
    )
  }

  private func encode<T: Encodable>(_ value: T) throws -> String {
    let data = try encoder.encode(value)
    return String(decoding: data, as: UTF8.self)
  }

  private static func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }
}
