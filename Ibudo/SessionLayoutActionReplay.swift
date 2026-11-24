import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

@MainActor
enum SessionLayoutActionReplay {
  struct SplitSlotCollision: Error {
    let refusal: ServerServiceError
  }

  private static let creationIDs: Set<ActionID> = [
    "workspace.create", "workspace_tab.create", "terminal.new_pane", "pane.split_right", "pane.split_down",
  ]

  static func supports(_ id: ActionID) -> Bool {
    creationIDs.contains(id) || [
      "workspace.rename", "workspace_tab.reorder", "workspace_tab.close", "workspace.delete", "pane.close",
      "pane.reorder_in_slot", "pane.move_to_slot", "pane.split_with_pane",
      "pane.move_left", "pane.move_right", "pane.move_up", "pane.move_down",
    ].contains(id.rawValue)
  }

  static func addCreationIDs(
    to request: ActionRequest, previousPanes: Set<PaneContentID>, store: WorkspaceStore?
  ) -> ActionRequest {
    guard creationIDs.contains(request.id), let store else { return request }
    for workspace in store.workspaces {
      for tab in workspace.tabStore.tabs {
        guard let pane = tab.paneContents.first(where: { !previousPanes.contains($0.id) }) else { continue }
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
    if request.id == "workspace.rename",
      let workspaceID = value("workspace_id", request) ?? context.workspace?.id.rawValue,
      !store.workspaces.contains(where: { $0.id.rawValue == workspaceID })
    {
      throw ServerServiceError.remote(
        code: "session_retry_refused", message: "The workspace is no longer available.")
    }
    if request.id == "pane.move_to_slot" {
      guard let tabID = value("workspace_tab_id", request).map({ WorkspaceTabID($0) }),
        let owner = store.workspace(containingTabID: tabID),
        let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
        let slotID = value("target_slot_id", request),
        tab.layoutState.slotRecords.contains(where: { $0.id.rawValue == slotID })
      else {
        throw ServerServiceError.remote(
          code: "session_retry_refused", message: "The layout changed. Try moving the pane again.")
      }
    }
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
        let owner = store.workspace(containingTabID: tabID),
        let tab = owner.tabStore.tabs.first(where: { $0.id == tabID })
      else { throw refusal }
      if request.id == "pane.split_right" || request.id == "pane.split_down",
        let slotID = value("new_slot_id", request),
        tab.layoutState.slotRecords.contains(where: { $0.id.rawValue == slotID })
      { throw SplitSlotCollision(refusal: refusal) }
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
    case "workspace_tab.close":
      let id = value("workspace_tab_id", request).map { WorkspaceTabID($0) } ?? context.workspaceTab?.id
      tabs = id.flatMap { store.workspace(containingTabID: $0) }?.tabStore.tabs.filter { $0.id == id } ?? []
    case "pane.close":
      let id = value("pane_id", request).map { PaneContentID($0) }
        ?? context.keyboardOwnerPane?.id ?? context.selectedPane?.id
      guard let id, let owner = store.workspace(containingPaneContentID: id),
        let pane = owner.tabStore.tabs.lazy.flatMap(\.paneContents).first(where: { $0.id == id })
      else { return [] }
      return [closeIdentity(pane)]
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
