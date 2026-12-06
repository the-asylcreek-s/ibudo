import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

@MainActor
enum SessionLayoutActionReplay {
  private static let paneTitleIDs: Set<ActionID> = ["pane.rename", "pane.clear_title"]

  static func supports(_ id: ActionID) -> Bool {
    editsTitle(id)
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

  private static func value(_ key: String, _ request: ActionRequest) -> String? {
    if case .string(let value)? = request.payload[key] { return value }
    return nil
  }
}
