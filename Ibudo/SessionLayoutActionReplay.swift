import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

@MainActor
enum SessionLayoutActionReplay {
  private static let creationIDs: Set<ActionID> = [
    "workspace.create", "workspace_tab.create", "terminal.new_pane", "pane.split_right", "pane.split_down", "ssh.connect_profile",
  ]
  private static let slotTargetIDs: Set<ActionID> = ["pane.move_to_slot", "pane.split_with_pane"]
  private static let paneTitleIDs: Set<ActionID> = ["pane.rename", "pane.clear_title"]
  private static let surfaceActionIDs = slotTargetIDs.union([
    "pane.split_right", "pane.split_down", "pane.close", "pane.reorder_in_slot",
    "pane.move_left", "pane.move_right", "pane.move_up", "pane.move_down",
  ])

  static func supports(_ id: ActionID) -> Bool {
    creationIDs.contains(id) || surfaceActionIDs.contains(id) || editsTitle(id) || [
      "workspace.rename", "workspace_tab.reorder", "workspace_tab.close", "workspace.delete",
      "file_preview.open",
    ].contains(id.rawValue)
  }

  static func editsTitle(_ id: ActionID) -> Bool {
    paneTitleIDs.contains(id) || id == "workspace_tab.rename" || id == "workspace_tab.clear_title"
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
    if paneTitleIDs.contains(request.id) {
      guard let paneID = value("pane_id", request),
        tab.paneContents.contains(where: { $0.id.rawValue == paneID })
      else {
        throw ServerServiceError.remote(
          code: "session_retry_refused", message: "The pane is no longer available.")
      }
      if installedRows.paneTabs.contains(where: { $0.id == paneID && $0.workspaceTabID == tab.id.rawValue }) {
        return nil
      }
    } else if installedRows.workspaceTabs.contains(where: { $0.id == tab.id.rawValue }) {
      return nil
    }

    var context = context
    context.workspaceTab = WorkspaceTabContext(id: tab.id, index: tab.displayIndex, title: tab.actionContextTitle)
    return context
  }

  static func destinationPanes(in request: ActionRequest, store: WorkspaceStore?) -> Set<PaneContentID> {
    guard slotTargetIDs.contains(request.id),
      let slotID = value("target_slot_id", request),
      let slot = addressedTab(in: request, store: store)?.layoutState.slotRecords.first(where: {
        $0.id.rawValue == slotID
      })
    else { return [] }

    // A split drop can move a pane out of its own slot. Only panes that stay there identify it.
    let sourceID = value("pane_id", request)
    let others = slot.contentIDs.filter { $0.rawValue != sourceID }
    return Set(others.isEmpty ? slot.contentIDs : others)
  }

  static func resolvingDestination(
    in request: ActionRequest, through panes: Set<PaneContentID>, store: WorkspaceStore?
  ) throws -> ActionRequest {
    guard slotTargetIDs.contains(request.id) else { return request }
    let tab = addressedTab(in: request, store: store)
    let slots = tab?.layoutState.slotRecords ?? []
    // Follow the panes the user dropped onto, for example into a slot reminted after a peer took
    // the original ID. Once they are spread over several slots the intended one is unknown.
    let candidates = slots.filter { !panes.isDisjoint(with: $0.contentIDs) }
    let slot = candidates.count == 1 ? candidates.first : nil
    guard let slot, let sourceID = value("pane_id", request),
      tab?.paneContents.contains(where: { $0.id.rawValue == sourceID }) == true
    else {
      let operation = request.id == "pane.move_to_slot" ? "moving" : "splitting"
      throw ServerServiceError.remote(
        code: "session_retry_refused", message: "The layout changed. Try \(operation) the pane again.")
    }
    var payload = request.payload
    payload["target_slot_id"] = .string(slot.id.rawValue)
    return ActionRequest(id: request.id, payload: payload)
  }

  private static func addressedTab(in request: ActionRequest, store: WorkspaceStore?) -> WorkspaceTabRecord? {
    guard let tabID = value("workspace_tab_id", request).map({ WorkspaceTabID($0) }) else { return nil }
    return store?.workspace(containingTabID: tabID)?.tabStore.tabs.first { $0.id == tabID }
  }

  static func validatePaneSurface(
    _ request: ActionRequest, context: ActionContextSnapshot, store: WorkspaceStore?,
    actionRegistry: ActionRegistry, surfaceForTab: PaneActionSurfaceLookup?, acknowledgedClose: Bool
  ) throws {
    guard surfaceActionIDs.contains(request.id), let store else { return }
    if request.id == "pane.close" {
      switch ActionDispatcher(registry: actionRegistry).availability(request, context: context) {
      case .available:
        break
      case .unavailable(let refusal), .hidden(let refusal):
        throw ServerServiceError.remote(code: "session_retry_refused", message: refusal.reason)
      }
    }
    guard let surfaceForTab else { return }
    let tabStore = context.workspaceTab.flatMap { store.workspace(containingTabID: $0.id)?.tabStore }
      ?? store.selectedTabStore
    let target = PaneActionTarget.resolve(request: request, context: context, store: tabStore)
    guard let tab = tabStore.tabs.first(where: { $0.id == target.tabID }),
      let paneID = target.paneID, tab.paneContents.contains(where: { $0.id == paneID })
    else { return }
    if request.id == "pane.close",
      tab.paneContents.count == 1
        || (!acknowledgedClose && tabStore.managedSSHCloseState.coveredPaneIDs.contains(paneID))
    {
      return
    }
    guard surfaceForTab(tab.id) != nil else {
      throw ServerServiceError.remote(
        code: "session_retry_refused", message: PaneActionHandlers.missingPaneSurface.reason)
    }
  }

  static func addCreationIDs(
    to request: ActionRequest, receipt: ActionDispatchReceipt,
    previousPanes: Set<PaneContentID>, store: WorkspaceStore?
  ) -> ActionRequest {
    guard creationIDs.contains(request.id), let store else { return request }
    let createdPane: String? = if case .string(let id) = receipt.details["pane_id"],
      request.id == "ssh.connect_profile"
    { id } else { nil }
    for workspace in store.workspaces {
      for tab in workspace.tabStore.tabs {
        guard let pane = tab.paneContents.first(where: { pane in
          if let createdPane { return pane.id.rawValue == createdPane }
          return !previousPanes.contains(pane.id)
        }) else { continue }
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

  static func createdSSHPane(
    _ request: ActionRequest, store: WorkspaceStore?
  ) -> (PaneContentRecord, WorkspaceTabID)? {
    guard request.id == "ssh.connect_profile", let rawID = value("new_pane_id", request),
      let owner = store?.workspace(containingPaneContentID: PaneContentID(rawID)),
      let tabID = owner.workspaceTabID,
      let pane = owner.tabStore.tabs.first(where: { $0.id == tabID })?
        .paneContents.first(where: { $0.id.rawValue == rawID })
    else { return nil }
    return (pane, tabID)
  }

  static func replaySSHCreation(
    _ pane: PaneContentRecord, tabID: WorkspaceTabID, store: WorkspaceStore?,
    surfaceForTab: PaneActionSurfaceLookup?
  ) -> ActionDispatchResult {
    guard let identity = pane.sshTerminalContext?.launchIdentity,
      let tabs = store?.workspace(containingTabID: tabID)?.tabStore
    else { return .unavailable(PaneActionHandlers.missingPaneSurface) }
    if let surface = surfaceForTab?(tabID) {
      guard let content = tabs.reserveSSHTerminalPaneContent(
        launchIdentity: identity, in: tabID, paneID: pane.id),
        case .succeeded = surface.performAppendPaneContent(content)
      else { return .unavailable(PaneActionHandlers.missingPaneSurface) }
    } else {
      guard case .created = tabs.createSSHTerminalPane(
        launchIdentity: identity, in: tabID, paneID: pane.id)
      else { return .unavailable(PaneActionHandlers.missingPaneSurface) }
    }
    return .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile"))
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
    if request.id == "file_preview.open" {
      guard let tabID = context.workspaceTab?.id,
        let workspace = store.workspace(containingTabID: tabID),
        context.workspace.map({ $0.id == workspace.workspaceID }) ?? true
      else {
        throw ServerServiceError.remote(
          code: "session_retry_refused", message: "The workspace tab is no longer available.")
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

@MainActor
extension SessionPersistenceCoordinator {
  func connectCreatedSSHPane(_ pane: PaneContentRecord, tabID: WorkspaceTabID) {
    guard !Self.isReplayingAction, !replaysLayoutAction("ssh.connect_profile"),
      didCommitSSHPaneCreation != nil
    else { return }
    Task { [weak self] in
      guard let self, await writeNowAndWait(reason: "ssh.connect_profile") else { return }
      didCommitSSHPaneCreation?(pane, tabID)
    }
  }
}
