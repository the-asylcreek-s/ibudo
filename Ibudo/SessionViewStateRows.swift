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

  struct DiffPane: Codable {
    var tabID: String
    var selectedFile: String?
    var displayMode: DiffPaneDisplayMode
    var fileRail: DiffPaneFileRailState
    var renderer: DiffPaneRendererRestoreState
  }

  /// This Mac's page in a browser pane. The shared row holds the page it was last pointed at.
  struct Browser: Codable {
    var tabID: String
    var url: URL
  }

  var version = 1
  var windows: [String: Window] = [:]
  var workspaces: [String: Workspace] = [:]
  var tabs: [String: Tab] = [:]
  var layouts: [String: Layout] = [:]
  var previews: [String: Preview] = [:]
  var diffPanes: [String: DiffPane] = [:]
  var browsers: [String: Browser] = [:]

  private enum CodingKeys: String, CodingKey {
    case version, windows, workspaces, tabs, layouts, previews, browsers
    case diffPanes = "diff"
  }

  /// Files written before IBD-361 keep Diff pane state under its old name.
  private enum LegacyCodingKeys: String, CodingKey {
    case changes
  }
}

extension SessionViewState {
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    version = try container.decode(Int.self, forKey: .version)
    windows = try container.decode([String: Window].self, forKey: .windows)
    workspaces = try container.decode([String: Workspace].self, forKey: .workspaces)
    tabs = try container.decode([String: Tab].self, forKey: .tabs)
    layouts = try container.decode([String: Layout].self, forKey: .layouts)
    previews = try container.decode([String: Preview].self, forKey: .previews)
    diffPanes =
      try container.decodeIfPresent([String: DiffPane].self, forKey: .diffPanes)
      ?? decoder.container(keyedBy: LegacyCodingKeys.self).decode([String: DiffPane].self, forKey: .changes)
    browsers = try container.decodeIfPresent([String: Browser].self, forKey: .browsers) ?? [:]
  }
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

    // A legacy window names the base workspace's tab itself. Rows saved later carry a base
    // workspace row, which reads its selection from here.
    if rows.workspaces.isEmpty, let window = decoded.window,
      let selected = window.legacySelectedWorkspaceTabID
    {
      result.workspaces["base"] = SessionViewState.Workspace(
        windowID: window.id, selectedTabID: selected)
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
      if case .diff(let context?) = pane.context {
        result.diffPanes[pane.id.rawValue] = SessionViewState.DiffPane(
          tabID: pane.workspaceTabID.rawValue, selectedFile: context.selectedFile,
          displayMode: context.displayMode, fileRail: context.fileRailState,
          renderer: context.rendererRestoreState)
      }
      if case .browser(.restored(let context)) = pane.context, let url = context.currentURL {
        result.browsers[pane.id.rawValue] = SessionViewState.Browser(
          tabID: pane.workspaceTabID.rawValue, url: url)
      }
    }
    return result
  }

  static func stripped(
    _ rows: SessionRowSnapshot, terminalDirectories: [PaneContentID: String]? = nil,
    browserURLs: [PaneContentID: String]? = nil, stripsProgramMetadata: Bool = false
  ) throws -> SessionRowSnapshot {
    try applying(
      nil, to: rows, terminalDirectories: terminalDirectories, browserURLs: browserURLs,
      stripsProgramMetadata: stripsProgramMetadata)
  }

  static func overlay(_ state: SessionViewState, on rows: SessionRowSnapshot) throws
    -> SessionRowSnapshot
  {
    try applying(state, to: rows)
  }

  static func terminalDirectories(in rows: SessionRowSnapshot) -> [PaneContentID: String] {
    var directories: [PaneContentID: String] = [:]
    for row in rows.paneTabs where row.kind == PaneKind.terminal.rawValue {
      let payload = (try? JSONSerialization.jsonObject(with: Data(row.payload.utf8))) as? JSON
      let context = payload?["terminalContext"] as? JSON
      directories[PaneContentID(row.id)] = context?["reportedCWD"] as? String
    }
    return directories
  }

  static func browserURLs(in rows: SessionRowSnapshot) -> [PaneContentID: String] {
    var urls: [PaneContentID: String] = [:]
    for row in rows.paneTabs where row.kind == PaneKind.browser.rawValue {
      let payload = (try? JSONSerialization.jsonObject(with: Data(row.payload.utf8))) as? JSON
      let context = payload?["browserContext"] as? JSON
      urls[PaneContentID(row.id)] = context?["currentURL"] as? String
    }
    return urls
  }

  static func paneTitles(in rows: SessionRowSnapshot) -> [PaneContentID: String] {
    var titles: [PaneContentID: String] = [:]
    for row in rows.paneTabs {
      let payload = (try? JSONSerialization.jsonObject(with: Data(row.payload.utf8))) as? JSON
      titles[PaneContentID(row.id)] = payload?["titleOverride"] as? String
    }
    return titles
  }

  static func workspaceTabTitles(in rows: SessionRowSnapshot) -> [WorkspaceTabID: String] {
    var titles: [WorkspaceTabID: String] = [:]
    for row in rows.workspaceTabs {
      let payload = (try? JSONSerialization.jsonObject(with: Data(row.payload.utf8))) as? JSON
      titles[WorkspaceTabID(row.id)] = payload?["titleOverride"] as? String
    }
    return titles
  }

  static func sharedContent(
    _ rows: SessionRowSnapshot, terminalDirectories: [PaneContentID: String]? = nil,
    browserURLs: [PaneContentID: String]? = nil,
    paneTitles: [PaneContentID: String]? = nil, workspaceTabTitles: [WorkspaceTabID: String]? = nil,
    stripsProgramMetadata: Bool = false
  ) throws -> SessionRowSnapshot {
    var result = try applying(
      nil, to: rows.withUpdatedAt(.distantPast), comparing: true,
      terminalDirectories: terminalDirectories, browserURLs: browserURLs, paneTitles: paneTitles,
      workspaceTabTitles: workspaceTabTitles, stripsProgramMetadata: stripsProgramMetadata)
    result.windows.sort { $0.id < $1.id }
    result.workspaces.sort { $0.id < $1.id }
    result.workspaceTabs.sort { $0.id < $1.id }
    result.paneTabs.sort { $0.id < $1.id }
    result.layoutSnapshots.sort { $0.workspaceTabID < $1.workspaceTabID }
    return result
  }

  private static func applying(
    _ state: SessionViewState?, to rows: SessionRowSnapshot, comparing: Bool = false,
    terminalDirectories: [PaneContentID: String]? = nil,
    browserURLs: [PaneContentID: String]? = nil,
    paneTitles: [PaneContentID: String]? = nil, workspaceTabTitles: [WorkspaceTabID: String]? = nil,
    stripsProgramMetadata: Bool = false
  ) throws -> SessionRowSnapshot {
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
      let payload = try patch(
        row.payload, versions: [1: SessionWindowPayloadV1.self, 2: SessionWindowPayloadV2.self],
        recovering: state != nil, comparing: comparing
      ) { json in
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
      let payload = try patch(
        row.payload, versions: [1: SessionWorkspacePayloadV1.self],
        recovering: state != nil, comparing: comparing
      ) { json in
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
      let payload = try patch(
        row.payload,
        versions: [1: SessionWorkspaceTabPayloadV1.self, 2: SessionWorkspaceTabPayloadV2.self],
        recovering: state != nil, comparing: comparing
      ) { json in
        if let workspaceTabTitles {
          json["titleOverride"] = workspaceTabTitles[WorkspaceTabID(row.id)]
        }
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
      let payload = try patch(
        row.payload, versions: [1: SessionPanePayloadV1.self],
        recovering: state != nil, comparing: comparing
      ) { json in
        if let paneTitles {
          json["titleOverride"] = paneTitles[PaneContentID(row.id)]
        }
        if row.kind == PaneKind.terminal.rawValue, var terminal = json["terminalContext"] as? JSON {
          if let terminalDirectories {
            terminal["reportedCWD"] = terminalDirectories[PaneContentID(row.id)]
          }
          if stripsProgramMetadata {
            terminal["titleMetadata"] = nil
            json["lastProgramTitle"] = nil
          }
          json["terminalContext"] = terminal
        } else if stripsProgramMetadata, row.kind == PaneKind.sshTerminal.rawValue {
          if var ssh = json["sshTerminalContext"] as? JSON {
            ssh["titleMetadata"] = nil
            json["sshTerminalContext"] = ssh
          }
          json["lastProgramTitle"] = nil
        }
        if var preview = json["filePreviewContext"] as? JSON {
          let view = state?.previews[row.id].flatMap {
            $0.tabID == row.workspaceTabID && row.kind == PaneKind.filePreview.rawValue ? $0 : nil
          }
          preview["scroll"] = try fragment(view?.scroll ?? FilePreviewScrollPosition())
          preview["selection"] = try view?.selection.map(fragment)
          json["filePreviewContext"] = preview
        }
        if var browser = json["browserContext"] as? JSON {
          // A row from the server holds the shared page; this Mac's own replaces it at load.
          if let view = state?.browsers[row.id], view.tabID == row.workspaceTabID,
            row.kind == PaneKind.browser.rawValue
          {
            browser["currentURL"] = view.url.absoluteString
          }
          if let browserURLs {
            browser["currentURL"] = browserURLs[PaneContentID(row.id)]
            browser["droppedCurrentURL"] = false
          }
          json["browserContext"] = browser
        }
        // Rows saved before IBD-361 keep the old key until the next capture rewrites them.
        let diffContextKey =
          json["diffContext"] == nil && json["changesContext"] != nil ? "changesContext" : "diffContext"
        if var changes = json[diffContextKey] as? JSON {
          let view = state?.diffPanes[row.id].flatMap {
            $0.tabID == row.workspaceTabID && PaneKind(persistedRawValue: row.kind) == .diff ? $0 : nil
          }
          changes["selectedFile"] = view?.selectedFile
          changes["displayMode"] = (view?.displayMode ?? .unified).rawValue
          changes["fileRailState"] = try view.map { try fragment($0.fileRail) }
          changes["rendererRestoreState"] = try fragment(
            view?.renderer ?? DiffPaneRendererRestoreState())
          json[diffContextKey] = changes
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
      let payload = try patch(
        row.payload, versions: [1: SessionLayoutPayloadV1.self],
        recovering: state != nil, comparing: comparing
      ) { json in
        guard var layout = json["layoutState"] as? JSON else { return }
        let leafIDs = Set(view == nil ? [] : leafSlotIDs(layout["root"] as? JSON))
        if comparing { layout["root"] = withoutBranchIDs(layout["root"]) }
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
            if comparing {
              slot["createdAt"] = nil
              slot["updatedAt"] = nil
            }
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

  /// The split view names its branches anew each time it rebuilds a tab, so a branch ID says
  /// nothing about the layout.
  private static func withoutBranchIDs(_ node: Any?) -> Any? {
    guard var node = node as? JSON, var branch = node["branch"] as? JSON else { return node }
    branch["id"] = nil
    branch["first"] = withoutBranchIDs(branch["first"])
    branch["second"] = withoutBranchIDs(branch["second"])
    node["branch"] = branch
    return node
  }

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
    _ payload: String, versions: [Int: any Decodable.Type], recovering: Bool, comparing: Bool,
    edit: (inout JSON) throws -> Void
  ) throws -> String {
    let data = Data(payload.utf8)
    guard var json = (try? JSONSerialization.jsonObject(with: data)) as? JSON,
      let version = json["version"] as? Int, let payloadType = versions[version]
    else {
      if recovering { return payload }
      throw CocoaError(.coderInvalidValue)
    }
    // Preserve the planner's recovery path for rows whose legacy payload could not decode.
    if recovering,
      (try? SessionRestoreRowDecoder.makeDecoder().decode(payloadType, from: data)) == nil
    {
      return payload
    }
    try edit(&json)
    if comparing { json["updatedAt"] = nil }
    return try String(
      decoding: JSONSerialization.data(withJSONObject: json, options: [.sortedKeys]), as: UTF8.self)
  }
}
