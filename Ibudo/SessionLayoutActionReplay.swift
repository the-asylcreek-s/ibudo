import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

@MainActor
enum SessionLayoutActionReplay {
  private static let creationIDs: Set<ActionID> = [
    "workspace.create", "workspace_tab.create",
  ]
  private static let paneTitleIDs: Set<ActionID> = ["pane.rename", "pane.clear_title"]

  static func supports(_ id: ActionID) -> Bool {
    creationIDs.contains(id) || editsTitle(id) || [
      "workspace.delete",
    ].contains(id.rawValue)
  }

  static func editsTitle(_ id: ActionID) -> Bool {
    paneTitleIDs.contains(id)
  }

  static func pinTitleTarget(
    _ request: ActionRequest, context: ActionContextSnapshot, store: WorkspaceStore?
  ) -> ActionRequest {
    guard paneTitleIDs.contains(request.id), let store else { return request }
    let tabs = context.workspaceTab.flatMap { store.workspace(containingTabID: $0.id)?.tabStore }
      ?? context.workspace.flatMap { store.workspaceRuntimeOwner(for: $0.id)?.tabStore }
      ?? store.selectedTabStore
    let target = PaneActionTarget.resolve(request: request, context: context, store: tabs)
    guard let tabID = target.tabID, let paneID = target.paneID else { return request }
    var payload = request.payload
    payload["workspace_tab_id"] = .string(tabID.rawValue)
    payload["pane_id"] = .string(paneID.rawValue)
    return ActionRequest(id: request.id, payload: payload)
  }

  static func titleReplayContext(
    _ request: ActionRequest, context: ActionContextSnapshot, store: WorkspaceStore?,
    installedRows: ServerSessionSnapshot
  ) throws -> ActionContextSnapshot? {
    guard let tab = addressedTab(in: request, store: store) else {
      throw ServerServiceError.remote(
        code: "session_retry_refused", message: "The workspace tab is no longer available.")
    }
    // Installing the peer layout already merges titles for surviving targets.
    guard let paneID = value("pane_id", request),
      tab.paneContents.contains(where: { $0.id.rawValue == paneID })
    else {
      throw ServerServiceError.remote(
        code: "session_retry_refused", message: "The pane is no longer available.")
    }
    if installedRows.paneTabs.contains(where: { $0.id == paneID && $0.workspaceTabID == tab.id.rawValue }) {
      return nil
    }

    var context = context
    context.workspaceTab = WorkspaceTabContext(id: tab.id, index: tab.displayIndex, title: tab.actionContextTitle)
    return context
  }

  private static func addressedTab(in request: ActionRequest, store: WorkspaceStore?) -> WorkspaceTabRecord? {
    guard let tabID = value("workspace_tab_id", request).map({ WorkspaceTabID($0) }) else { return nil }
    return store?.workspace(containingTabID: tabID)?.tabStore.tabs.first { $0.id == tabID }
  }

  static func addCreationIDs(
    to request: ActionRequest, previousPanes: Set<PaneContentID>, store: WorkspaceStore?
  ) -> ActionRequest {
    guard creationIDs.contains(request.id), let store else { return request }
    for workspace in store.workspaces {
      for tab in workspace.tabStore.tabs {
        guard let pane = tab.paneContents.first(where: { !previousPanes.contains($0.id) })
        else { continue }
        var payload = request.payload
        payload["new_pane_id"] = .string(pane.id.rawValue)
        if request.id == "workspace.create" {
          payload["new_workspace_id"] = .string(workspace.id.rawValue)
        }
        if request.id == "workspace.create" || request.id == "workspace_tab.create" {
          payload["new_tab_id"] = .string(tab.id.rawValue)
        }
        if let slot = tab.layoutState.slotRecords.first(where: { $0.contentIDs.contains(pane.id) }) {
          payload["new_slot_id"] = .string(slot.id.rawValue)
        }
        return ActionRequest(id: request.id, payload: payload)
      }
    }
    return request
  }

  static func validateTarget(
    _ request: ActionRequest, context: ActionContextSnapshot, store: WorkspaceStore?
  ) throws {
    guard let store else { return }
    guard creationIDs.contains(request.id) else { return }
    let refusal = ServerServiceError.remote(
      code: "session_retry_refused", message: "The layout changed. Try creating the pane again.")
    guard let paneID = value("new_pane_id", request),
      store.workspace(containingPaneContentID: PaneContentID(paneID)) == nil
    else { throw refusal }
    if let workspaceID = value("new_workspace_id", request) {
      guard !store.workspaces.contains(where: { $0.id.rawValue == workspaceID }) else { throw refusal }
    } else {
      guard let owner = context.workspace?.id, store.workspaces.contains(where: { $0.id == owner })
      else { throw refusal }
    }
    if let tabID = value("new_tab_id", request) {
      guard store.workspace(containingTabID: WorkspaceTabID(tabID)) == nil else { throw refusal }
    } else if request.id != "workspace.create" {
      guard let tabID = value("workspace_tab_id", request).map({ WorkspaceTabID($0) })
        ?? context.workspaceTab?.id,
        store.workspace(containingTabID: tabID) != nil
      else { throw refusal }
    }
  }

  static func closeContents(
    _ request: ActionRequest, context: ActionContextSnapshot, store: WorkspaceStore?
  ) -> Set<String>? {
    guard let store else { return nil }
    let tabs: [WorkspaceTabRecord]
    switch request.id {
    case "workspace.delete":
      let id = value("workspace_id", request).map { WorkspaceID($0) } ?? context.workspace?.id
      tabs = store.workspaces.first(where: { $0.id == id })?.tabStore.tabs ?? []
    default:
      return nil
    }
    return Set(tabs.flatMap { ["tab:\($0.id.rawValue)"] + $0.paneContents.map(closeIdentity) })
  }

  private static func closeIdentity(_ pane: PaneContentRecord) -> String {
    let base = "pane:\(pane.id.rawValue):\(pane.kind.rawValue)"
    if let resource = pane.sshTerminalContext?.serverResource {
      return "\(base):\(resource.owner.serverID):\(resource.owner.epoch):\(resource.connectionID):\(resource.generation)"
    }
    if let pending = pane.sshTerminalContext?.pendingServerConnection {
      return "\(base):\(pending.owner.serverID):\(pending.owner.epoch):\(pending.operationID)"
    }
    return base
  }

  private static func value(_ key: String, _ request: ActionRequest) -> String? {
    if case .string(let value)? = request.payload[key] { return value }
    return nil
  }
}
