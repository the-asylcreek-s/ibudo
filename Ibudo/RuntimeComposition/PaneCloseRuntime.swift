import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// Closes a pane or a tab, or deletes a workspace. The owner Mac and a viewer take the same path:
/// the server decides whether the user must confirm, edits the layout, and ends the terminal or SSH
/// connection. This Mac only sends the command and waits for the rows to leave the store.
@MainActor
struct PaneCloser {
  enum Target: Equatable, Sendable {
    case pane(PaneContentID, in: WorkspaceTabID)
    case tab(WorkspaceTabID)
    /// The floating pane: asked about as a pane, closed with its tab.
    case floating(WorkspaceTabID)
    case workspace(WorkspaceID)
  }

  typealias Sender = @MainActor (Target, _ acknowledged: Bool) async throws -> Void

  /// The SSH panes a close covers, and the state of the workspace that shows them closing.
  struct SSHScope {
    let paneIDs: Set<PaneContentID>
    let state: ManagedSSHCloseState
  }

  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  let isPresent: @MainActor (Target) -> Bool
  /// Nil when the target holds no SSH pane.
  var sshScope: @MainActor (Target) -> SSHScope? = { _ in nil }
  let layoutChanges: LayoutChangeSignal
  var presenceWait: Duration = .seconds(3)
  var isFloating: @MainActor (WorkspaceTabID) -> Bool = { _ in false }

  func close(
    pane paneID: PaneContentID, in tabID: WorkspaceTabID, confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    // The server refuses to close a tab's last pane, and a floating pane alone in its tab is that.
    await run(
      isFloating(tabID) ? .floating(tabID) : .pane(paneID, in: tabID), confirmation: confirmation)
  }

  func closeTab(
    _ tabID: WorkspaceTabID, confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    await run(.tab(tabID), confirmation: confirmation)
  }

  func deleteWorkspace(
    _ workspaceID: WorkspaceID, confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    await run(.workspace(workspaceID), confirmation: confirmation)
  }

  private func run(
    _ target: Target, confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    let actionID = Self.actionID(for: target)
    guard let send = sender() else {
      return unavailable("The session is not available.", code: "session_unavailable")
    }
    var acknowledged = false
    if case .confirmed = confirmation { acknowledged = true }
    let wasPresent = isPresent(target)
    var notFound: Error?
    do {
      try await sendMarkingSSHClosing(send, target, acknowledged)
    } catch {
      // A close already running for this target answers a second one "not found" while the
      // target is still leaving, so the store has the last word. A target this Mac never had
      // was not closed by anyone.
      guard wasPresent,
        ["pane_not_found", "tab_not_found", "workspace_not_found"].contains(Self.code(of: error))
      else {
        return result(for: error, target: target)
      }
      notFound = error
    }
    guard await layoutChanges.wait(timeout: presenceWait, until: { !isPresent(target) }) else {
      if let notFound { return result(for: notFound, target: target) }
      return unavailable(ImagePasteNotificationService.closeUnconfirmed, code: "close_not_applied")
    }
    return .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  /// Shows the closing indicator and refuses repeat clicks while the server closes an SSH pane.
  private func sendMarkingSSHClosing(
    _ send: Sender, _ target: Target, _ acknowledged: Bool
  ) async throws {
    // A close already marking these panes keeps the mark until it ends.
    guard let ssh = sshScope(target), !ssh.paneIDs.isSubset(of: ssh.state.coveredPaneIDs) else {
      return try await send(target, acknowledged)
    }
    let scope: ManagedSSHCloseState.Scope
    switch target {
    case .pane(let paneID, _): scope = .pane(paneID)
    case .tab(let tabID), .floating(let tabID): scope = .tab(tabID)
    case .workspace: scope = .workspace
    }
    ssh.state.begin(scope, covering: ssh.paneIDs, managedPaneIDs: ssh.paneIDs)
    defer { ssh.state.end(scope, covering: ssh.paneIDs, managedPaneIDs: ssh.paneIDs) }
    try await send(target, acknowledged)
  }

  private func unavailable(_ reason: String, code: String) -> ActionDispatchResult {
    .unavailable(ActionUnavailable(reason: reason, diagnosticCode: code))
  }

  private static func actionID(for target: Target) -> ActionID {
    switch target {
    case .pane, .floating: return "pane.close"
    case .tab: return "workspace_tab.close"
    case .workspace: return "workspace.delete"
    }
  }

  private static func code(of error: Error) -> String {
    switch error {
    case ServerServiceError.remote(let remoteCode, _),
      ServerServiceError.remoteWithPhase(let remoteCode, _, _):
      return remoteCode
    case ServerServiceError.timeout: return "timeout"
    case ServerServiceError.disconnected: return "disconnected"
    case ServerServiceError.staleIdentity: return "stale_identity"
    default: return String(describing: error)
    }
  }

  private func result(for error: Error, target: Target) -> ActionDispatchResult {
    let code = Self.code(of: error)
    let reason: String
    switch code {
    case "requires_confirmation":
      return .requiresConfirmation(prompt(for: target))
    case "last_pane_rejected": reason = "Cannot close the last pane."
    case "last_workspace_tab": reason = "Cannot close the last workspace tab."
    case "pane_not_found": reason = "Pane was not found."
    case "tab_not_found": reason = "Workspace tab was not found."
    case "workspace_not_found": reason = "Workspace was not found."
    case "protected_default_workspace": reason = "The default workspace cannot be deleted."
    case "timeout", "disconnected", "stale_identity":
      reason = ImagePasteNotificationService.closeUnconfirmed
    default: reason = "The close was refused."
    }
    return .unavailable(ActionUnavailable(reason: reason, diagnosticCode: code))
  }

  /// One wording for every close that would end something: the server asks only then.
  private func prompt(for target: Target) -> ActionConfirmationPrompt {
    let subject: String
    var title = "Close Tab?"
    var message = "This ends a running command or SSH session."
    switch target {
    case .pane(let paneID, _):
      subject = paneID.rawValue
      title = "Close Pane?"
    case .floating(let tabID):
      subject = tabID.rawValue
      title = "Close Pane?"
    case .tab(let tabID): subject = tabID.rawValue
    case .workspace(let workspaceID):
      subject = workspaceID.rawValue
      title = "Delete Workspace?"
      message = "This closes all its tabs and panes, and ends their running commands and SSH sessions."
    }
    return ActionConfirmationPrompt(
      id: "terminal-close-\(subject)", title: title,
      message: message, destructive: true)
  }

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { target, acknowledged in
      switch target {
      case .pane(let paneID, _):
        try await commands.closePane(paneID: paneID.rawValue, acknowledged: acknowledged)
      case .tab(let tabID), .floating(let tabID):
        try await commands.closeTab(tabID: tabID.rawValue, acknowledged: acknowledged)
      case .workspace(let workspaceID):
        try await commands.deleteWorkspace(id: workspaceID.rawValue, acknowledged: acknowledged)
      }
    }
  }

  /// The SSH panes of a pane, tab or workspace, looked up in one workspace store.
  static func sshScope(_ target: Target, in workspaceStore: WorkspaceStore) -> SSHScope? {
    let tabID: WorkspaceTabID
    switch target {
    case .pane(_, let id), .tab(let id), .floating(let id): tabID = id
    case .workspace(let workspaceID):
      guard let workspace = workspaceStore.workspaces.first(where: { $0.id == workspaceID })
      else { return nil }
      let ssh = workspace.tabStore.tabs.flatMap(\.paneContents).filter { $0.kind == .sshTerminal }
        .map(\.id)
      return ssh.isEmpty
        ? nil : SSHScope(paneIDs: Set(ssh), state: workspace.tabStore.managedSSHCloseState)
    }
    guard let workspace = workspaceStore.workspace(containingTabID: tabID),
      let tab = workspace.tabStore.tabs.first(where: { $0.id == tabID })
    else { return nil }
    var ssh = tab.paneContents.filter { $0.kind == .sshTerminal }.map(\.id)
    if case .pane(let paneID, _) = target { ssh = ssh.filter { $0 == paneID } }
    return ssh.isEmpty
      ? nil : SSHScope(paneIDs: Set(ssh), state: workspace.tabStore.managedSSHCloseState)
  }

  /// Whether closing a pane of the tab has to close the floating tab.
  static func isFloating(_ tabID: WorkspaceTabID, in workspaceStore: WorkspaceStore) -> Bool {
    guard let tabs = workspaceStore.workspace(containingTabID: tabID)?.tabStore,
      tabs.floatingTabID == tabID
    else { return false }
    return tabs.tabs.first { $0.id == tabID }?.paneContents.count == 1
  }

  /// A pane's or tab's presence in one workspace store.
  static func isPresent(_ target: Target, in workspaceStore: WorkspaceStore) -> Bool {
    switch target {
    case .pane(let paneID, let tabID):
      return workspaceStore.workspace(containingTabID: tabID)?.tabStore.tabs
        .first(where: { $0.id == tabID })?.paneContents.contains(where: { $0.id == paneID })
        ?? false
    case .tab(let tabID), .floating(let tabID):
      return workspaceStore.workspace(containingTabID: tabID) != nil
    case .workspace(let workspaceID):
      return workspaceStore.workspaces.contains { $0.id == workspaceID }
    }
  }
}
