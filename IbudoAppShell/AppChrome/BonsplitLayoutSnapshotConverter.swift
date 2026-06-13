import Bonsplit
import Foundation
import IbudoCore
import IbudoPaneRuntime

struct BonsplitLayoutSnapshotInput {
  let tree: ExternalTreeNode
  let geometry: LayoutSnapshot
  let controller: BonsplitController
  let paneIDMap: [PaneID: PaneSlotID]
  let tabIDMap: [TabID: PaneContentID]
  let existingSlotRecordsByID: [PaneSlotID: PaneSlotRecord]
}

enum BonsplitLayoutSnapshotConverter {
  @MainActor
  static func snapshot(_ input: BonsplitLayoutSnapshotInput) -> WorkspaceTabLayoutState {
    let paneIDsBySnapshotID = BonsplitIdentifierBridge.paneIDIndex(controller: input.controller)
    let tabIDsBySnapshotID = BonsplitIdentifierBridge.tabIDIndex(controller: input.controller)
    let root = convert(
      tree: input.tree,
      paneIDsBySnapshotID: paneIDsBySnapshotID,
      paneIDMap: input.paneIDMap
    )
    let slotRecords = input.geometry.panes.compactMap { pane -> PaneSlotRecord? in
      guard
        let bonsplitPaneID = paneIDsBySnapshotID[pane.paneId],
        let slotID = input.paneIDMap[bonsplitPaneID]
      else {
        return nil
      }

      let contentIDs = pane.tabIds.compactMap { snapshotTabID in
        tabIDsBySnapshotID[snapshotTabID].flatMap { input.tabIDMap[$0] }
      }
      let selectedContentID =
        pane.selectedTabId
        .flatMap { tabIDsBySnapshotID[$0] }
        .flatMap { input.tabIDMap[$0] }
        ?? contentIDs.first

      return PaneSlotRecord(
        id: slotID,
        contentIDs: contentIDs,
        selectedContentID: selectedContentID,
        createdAt: input.existingSlotRecordsByID[slotID]?.createdAt
          ?? Date(timeIntervalSince1970: input.geometry.timestamp),
        updatedAt: Date(timeIntervalSince1970: input.geometry.timestamp)
      )
    }
    let selectedSlotID = input.geometry.focusedPaneId
      .flatMap { paneIDsBySnapshotID[$0] }
      .flatMap { input.paneIDMap[$0] }

    return WorkspaceTabLayoutState(
      root: root,
      selectedSlotID: selectedSlotID,
      slotRecords: slotRecords,
      lastGeometrySnapshot: LayoutGeometrySnapshot(
        frames: input.geometry.panes.compactMap { pane in
          guard
            let bonsplitPaneID = paneIDsBySnapshotID[pane.paneId],
            let slotID = input.paneIDMap[bonsplitPaneID]
          else {
            return nil
          }
          return LayoutFrame(
            slotID: slotID,
            x: pane.frame.x,
            y: pane.frame.y,
            width: pane.frame.width,
            height: pane.frame.height
          )
        },
        capturedAt: Date(timeIntervalSince1970: input.geometry.timestamp)
      )
    )
  }

  private static func convert(
    tree: ExternalTreeNode,
    paneIDsBySnapshotID: [String: PaneID],
    paneIDMap: [PaneID: PaneSlotID]
  ) -> SerializedSplitLayoutNode {
    switch tree {
    case .pane(let pane):
      guard
        let bonsplitPaneID = paneIDsBySnapshotID[pane.id],
        let slotID = paneIDMap[bonsplitPaneID]
      else {
        return .leaf(slotID: PaneSlotID("unknown-\(pane.id)"))
      }
      return .leaf(slotID: slotID)
    case .split(let split):
      return .split(
        SerializedSplitLayoutBranch(
          id: split.id,
          axis: split.orientation == "vertical" ? .vertical : .horizontal,
          ratio: split.dividerPosition,
          first: convert(
            tree: split.first,
            paneIDsBySnapshotID: paneIDsBySnapshotID,
            paneIDMap: paneIDMap
          ),
          second: convert(
            tree: split.second,
            paneIDsBySnapshotID: paneIDsBySnapshotID,
            paneIDMap: paneIDMap
          )
        )
      )
    }
  }
}

enum BonsplitIdentifierBridge {
  private struct EncodedIdentifier: Decodable {
    let id: String
  }

  @MainActor
  static func paneIDIndex(controller: BonsplitController) -> [String: PaneID] {
    Dictionary(
      uniqueKeysWithValues: controller.allPaneIds.compactMap { paneID in
        externalID(for: paneID).map { ($0, paneID) }
      }
    )
  }

  @MainActor
  static func tabIDIndex(controller: BonsplitController) -> [String: TabID] {
    Dictionary(
      uniqueKeysWithValues: controller.allTabIds.compactMap { tabID in
        externalID(for: tabID).map { ($0, tabID) }
      }
    )
  }

  private static func externalID<ID: Encodable>(for id: ID) -> String? {
    guard
      let data = try? JSONEncoder().encode(id),
      let encodedIdentifier = try? JSONDecoder().decode(EncodedIdentifier.self, from: data)
    else {
      return nil
    }
    return encodedIdentifier.id
  }
}
