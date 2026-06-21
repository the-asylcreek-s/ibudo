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
    from store: WorkspaceTabStore,
    selectedWindowID: String,
    windowMetadata: SessionWindowMetadata? = nil,
    now: Date
  ) throws -> SessionRowSnapshot {
    let selectedTabID = store.selectedTabID.rawValue
    let windowPayload = try encode(
      SessionWindowPayloadV1(
        workspaceID: "default",
        selectedWorkspaceTabID: selectedTabID,
        windowFrame: windowMetadata?.frame,
        isMiniaturized: windowMetadata?.isMiniaturized ?? false,
        isFullscreen: windowMetadata?.isFullscreen ?? false,
        updatedAt: now
      )
    )
    let tabs = try store.tabs.enumerated().map { position, tab in
      SessionWorkspaceTabRow(
        id: tab.id.rawValue,
        windowID: selectedWindowID,
        position: position,
        payload: try encode(SessionWorkspaceTabPayloadV1(tab: tab)),
        updatedAt: now
      )
    }
    let panes: [SessionPaneTabRow] = try store.tabs.flatMap { tab -> [SessionPaneTabRow] in
      let paneByID = Dictionary(uniqueKeysWithValues: tab.paneContents.map { ($0.id, $0) })
      let layoutState = projectedLayoutState(from: tab.layoutState)
      let slotByID = Dictionary(uniqueKeysWithValues: layoutState.slotRecords.map { ($0.id, $0) })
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
    let layouts = try store.tabs.map { tab in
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
    return SessionRowSnapshot(
      windows: [SessionWindowRow(id: selectedWindowID, payload: windowPayload, updatedAt: now)],
      workspaceTabs: tabs,
      paneTabs: panes,
      layoutSnapshots: layouts,
      updatedAt: now
    )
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
