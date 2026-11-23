import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage

struct SessionViewState: Codable {
  struct Window: Codable {
    var selectedWorkspaceID: String?
    var legacySelectedTabID: String?
    var frame: SessionWindowFramePayloadV1?
    var isMiniaturized: Bool
    var isFullscreen: Bool
  }

  struct Workspace: Codable {
    var windowID: String
    var selectedTabID: String
  }

  struct Tab: Codable {
    var windowID: String
    var workspaceID: String
    var selectedPaneID: String?
    var lastTerminalPaneID: String?
    var focusHistory: [String]
    var lastProgramTitle: String?
    var sidebar: SessionRightSidebarPayloadV1
  }

  struct Layout: Codable {
    var selectedSlotID: String?
    var geometry: LayoutGeometrySnapshot?
    var selectedContentBySlot: [String: String]
  }

  struct Preview: Codable {
    var tabID: String
    var scroll: FilePreviewScrollPosition
    var selection: FilePreviewSelection?
  }

  struct Changes: Codable {
    var tabID: String
    var selectedFile: String?
    var displayMode: ChangesPaneDisplayMode
    var fileRail: ChangesPaneFileRailState
    var renderer: ChangesPaneRendererRestoreState
  }

  var version = 1
  var windows: [String: Window] = [:]
  var workspaces: [String: Workspace] = [:]
  var tabs: [String: Tab] = [:]
  var layouts: [String: Layout] = [:]
  var previews: [String: Preview] = [:]
  var changes: [String: Changes] = [:]
}

@MainActor
enum SessionViewStateRows {
  private typealias JSON = [String: Any]

  static func extract(_ rows: SessionRowSnapshot) -> SessionViewState {
    let decoded = SessionRestoreRowDecoder().decodeRows(rows)
    var result = SessionViewState()
    if let window = decoded.window {
      let workspaceIDs = Set(decoded.workspaces.map { $0.id.rawValue }).union(["base"])
      let selected = [window.rowSelectedWorkspaceID, window.payloadSelectedWorkspaceID]
        .compactMap { $0?.rawValue }.first(where: workspaceIDs.contains)
      result.windows[window.id] = SessionViewState.Window(
        selectedWorkspaceID: selected, legacySelectedTabID: window.legacySelectedWorkspaceTabID,
        frame: window.payload?.windowFrame, isMiniaturized: window.payload?.isMiniaturized ?? false,
        isFullscreen: window.payload?.isFullscreen ?? false)
    }

    for workspace in decoded.workspaces {
      guard let selected = workspace.payload.selectedWorkspaceTabID,
        let row = rows.workspaces.first(where: { $0.id == workspace.rowID })
      else { continue }
      result.workspaces[workspace.id.rawValue] = SessionViewState.Workspace(
        windowID: row.windowID, selectedTabID: selected)
    }

    let panesByTab = Dictionary(grouping: decoded.panes, by: \.workspaceTabID)
    for tab in decoded.tabs {
      let id = tab.id.rawValue
      guard let row = rows.workspaceTabs.first(where: { $0.id == id }) else { continue }
      result.tabs[id] = SessionViewState.Tab(
        windowID: row.windowID, workspaceID: tab.workspaceID.rawValue,
        selectedPaneID: tab.payload.selectedPaneContentID,
        lastTerminalPaneID: tab.payload.lastFocusedTerminalLikePaneContentID,
        focusHistory: tab.payload.focusHistory, lastProgramTitle: tab.payload.lastProgramTitle,
        sidebar: tab.payload.sidebarState)
      if case .restored(let layout) = decoded.layouts.resolve(
        tabID: tab.id, paneIDs: (panesByTab[tab.id] ?? []).map(\.id))
      {
        result.layouts[id] = SessionViewState.Layout(
          selectedSlotID: layout.selectedSlotID?.rawValue, geometry: layout.lastGeometrySnapshot,
          selectedContentBySlot: Dictionary(
            uniqueKeysWithValues: layout.slotRecords.compactMap { slot in
              slot.selectedContentID.map { (slot.id.rawValue, $0.rawValue) }
            }))
      }
    }

    for pane in decoded.panes {
      if case .filePreview(let context?) = pane.context {
        result.previews[pane.id.rawValue] = SessionViewState.Preview(
          tabID: pane.workspaceTabID.rawValue, scroll: context.scroll, selection: context.selection)
      }
      if case .changes(let context?) = pane.context {
        result.changes[pane.id.rawValue] = SessionViewState.Changes(
          tabID: pane.workspaceTabID.rawValue, selectedFile: context.selectedFile,
          displayMode: context.displayMode, fileRail: context.fileRailState,
          renderer: context.rendererRestoreState)
      }
    }
    return result
  }

  static func stripped(_ rows: SessionRowSnapshot) throws -> SessionRowSnapshot {
    try applying(nil, to: rows)
  }

  static func overlay(_ state: SessionViewState, on rows: SessionRowSnapshot) throws
    -> SessionRowSnapshot
  {
    try applying(state, to: rows)
  }

  private static func applying(_ state: SessionViewState?, to rows: SessionRowSnapshot) throws
    -> SessionRowSnapshot
  {
    var result = rows
    let workspacesByWindow = Dictionary(grouping: rows.workspaces, by: \.windowID)
    let tabsByWindow = Dictionary(grouping: rows.workspaceTabs, by: \.windowID)
    let panesByTab = Dictionary(grouping: rows.paneTabs, by: \.workspaceTabID)

    result.windows = try rows.windows.map { row in
      let workspaces = workspacesByWindow[row.id] ?? []
      let tabs = tabsByWindow[row.id] ?? []
      let neutral =
        workspaces.first { $0.id == "base" }?.id
        ?? workspaces.min { ($0.position, $0.id) < ($1.position, $1.id) }?.id ?? "base"
      let view = state?.windows[row.id]
      let selected =
        view?.selectedWorkspaceID.flatMap { id in
          workspaces.first { $0.id == id || (id == "base" && $0.id == "default") }?.id
            ?? (id == "base" && rows.workspaces.isEmpty ? id : nil)
        } ?? neutral
      var patched = false
      let payload = try patch(row.payload, versions: [1, 2], recovering: state != nil) { json in
        patched = true
        let legacy = json["version"] as? Int == 1
        json[legacy ? "workspaceID" : "selectedWorkspaceID"] = selected
        json["selectedWorkspaceTabID"] =
          legacy && rows.workspaces.isEmpty
          ? view?.legacySelectedTabID.flatMap { id in
            tabs.contains { $0.id == id && workspaceID($0.workspaceID) == "base" } ? id : nil
          } : nil
        json["windowFrame"] = try view?.frame.map(fragment)
        json["isMiniaturized"] = view?.isMiniaturized ?? false
        json["isFullscreen"] = view?.isFullscreen ?? false
      }
      return SessionWindowRow(
        id: row.id, selectedWorkspaceID: patched ? selected : row.selectedWorkspaceID,
        payload: payload, updatedAt: row.updatedAt)
    }

    result.workspaces = try rows.workspaces.map { row in
      let view = state?.workspaces[workspaceID(row.id)]
      let payload = try patch(row.payload, versions: [1], recovering: state != nil) { json in
        json["selectedWorkspaceTabID"] = view.flatMap { view in
          guard view.windowID == row.windowID else { return nil }
          return tabsByWindow[row.windowID]?.contains {
            $0.id == view.selectedTabID && workspaceID($0.workspaceID) == workspaceID(row.id)
          } == true ? view.selectedTabID : nil
        }
      }
      return SessionWorkspaceRow(
        id: row.id, windowID: row.windowID, position: row.position,
        payload: payload, updatedAt: row.updatedAt)
    }

    result.workspaceTabs = try rows.workspaceTabs.map { row in
      let view = state?.tabs[row.id].flatMap {
        $0.windowID == row.windowID && $0.workspaceID == workspaceID(row.workspaceID) ? $0 : nil
      }
      let panes = panesByTab[row.id] ?? []
      let paneIDs = Set(panes.map(\.id))
      let payload = try patch(row.payload, versions: [1, 2], recovering: state != nil) { json in
        json["focusedPaneContentID"] = nil
        json["selectedPaneContentID"] = view?.selectedPaneID.flatMap {
          paneIDs.contains($0) ? $0 : nil
        }
        json["lastFocusedTerminalLikePaneContentID"] = view?.lastTerminalPaneID.flatMap { id in
          panes.contains { $0.id == id && PaneKind(rawValue: $0.kind)?.isTerminalLike == true }
            ? id : nil
        }
        json["focusHistory"] = view?.focusHistory.filter(paneIDs.contains) ?? []
        json["lastProgramTitle"] = view?.lastProgramTitle
        json["sidebarState"] = try fragment(view?.sidebar ?? SessionRightSidebarPayloadV1(.init()))
      }
      return SessionWorkspaceTabRow(
        id: row.id, windowID: row.windowID, workspaceID: row.workspaceID, position: row.position,
        payload: payload, updatedAt: row.updatedAt)
    }

    result.paneTabs = try rows.paneTabs.map { row in
      let payload = try patch(row.payload, versions: [1], recovering: state != nil) { json in
        if var preview = json["filePreviewContext"] as? JSON {
          let view = state?.previews[row.id].flatMap {
            $0.tabID == row.workspaceTabID && row.kind == PaneKind.filePreview.rawValue ? $0 : nil
          }
          preview["scroll"] = try fragment(view?.scroll ?? FilePreviewScrollPosition())
          preview["selection"] = try view?.selection.map(fragment)
          json["filePreviewContext"] = preview
        }
        if var changes = json["changesContext"] as? JSON {
          let view = state?.changes[row.id].flatMap {
            $0.tabID == row.workspaceTabID && row.kind == PaneKind.changes.rawValue ? $0 : nil
          }
          changes["selectedFile"] = view?.selectedFile
          changes["displayMode"] = (view?.displayMode ?? .unified).rawValue
          changes["fileRailState"] = try view.map { try fragment($0.fileRail) }
          changes["rendererRestoreState"] = try fragment(
            view?.renderer ?? ChangesPaneRendererRestoreState())
          json["changesContext"] = changes
        }
      }
      return SessionPaneTabRow(
        id: row.id, workspaceTabID: row.workspaceTabID, position: row.position,
        kind: row.kind, payload: payload, updatedAt: row.updatedAt)
    }

    let tabs = Dictionary(grouping: rows.workspaceTabs, by: \.id)
    result.layoutSnapshots = try rows.layoutSnapshots.map { row in
      let tabID = row.workspaceTabID
      let view: SessionViewState.Layout? = state?.layouts[tabID].flatMap { layout in
        guard let parent = state?.tabs[tabID], let tab = tabs[tabID]?.first,
          parent.windowID == tab.windowID, parent.workspaceID == workspaceID(tab.workspaceID)
        else { return nil }
        return layout
      }
      let paneIDs = Set((panesByTab[tabID] ?? []).map(\.id))
      let payload = try patch(row.payload, versions: [1], recovering: state != nil) { json in
        guard var layout = json["layoutState"] as? JSON else { return }
        let leafIDs = Set(leafSlotIDs(layout["root"] as? JSON))
        layout["selectedSlotID"] = view?.selectedSlotID.flatMap { leafIDs.contains($0) ? $0 : nil }
        layout["lastGeometrySnapshot"] = try view?.geometry.map { geometry in
          try fragment(
            LayoutGeometrySnapshot(
              frames: geometry.frames.filter { leafIDs.contains($0.slotID.rawValue) },
              capturedAt: geometry.capturedAt))
        }
        if let slots = layout["slotRecords"] as? [JSON] {
          layout["slotRecords"] = slots.map { slot in
            var slot = slot
            slot["selectedContentID"] = (slot["id"] as? String).flatMap { id in
              guard leafIDs.contains(id), let selected = view?.selectedContentBySlot[id],
                paneIDs.contains(selected),
                (slot["contentIDs"] as? [String])?.contains(selected) == true
              else { return nil }
              return selected
            }
            return slot
          }
        }
        json["layoutState"] = layout
      }
      return SessionLayoutSnapshotRow(
        workspaceTabID: tabID, layoutVersion: row.layoutVersion, payload: payload,
        updatedAt: row.updatedAt)
    }
    return result
  }

  private static func workspaceID(_ id: String) -> String { id == "default" ? "base" : id }

  private static func leafSlotIDs(_ root: JSON?) -> [String] {
    guard let root, let data = try? JSONSerialization.data(withJSONObject: root),
      let node = try? SessionRestoreRowDecoder.makeDecoder()
        .decode(SerializedSplitLayoutNode.self, from: data)
    else { return [] }
    return node.leafSlotIDs.map(\.rawValue)
  }

  private static func fragment<T: Encodable>(_ value: T) throws -> Any {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    return try JSONSerialization.jsonObject(
      with: encoder.encode(value), options: [.fragmentsAllowed])
  }

  private static func patch(
    _ payload: String, versions: Set<Int>, recovering: Bool, edit: (inout JSON) throws -> Void
  ) throws -> String {
    guard var json = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? JSON,
      let version = json["version"] as? Int, versions.contains(version)
    else {
      if recovering { return payload }
      throw CocoaError(.coderInvalidValue)
    }
    try edit(&json)
    return try String(
      decoding: JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]), as: UTF8.self)
  }
}
