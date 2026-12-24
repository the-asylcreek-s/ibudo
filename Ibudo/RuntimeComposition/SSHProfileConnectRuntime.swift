import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// Connects a saved SSH profile by asking the server for the pane. The owner Mac and a viewer take
/// the same path: the server creates the pane and starts the connection, and this Mac waits for the
/// pane to arrive on the session stream, then takes focus if the user is still where they clicked.
@MainActor
struct SSHProfileConnector {
  typealias Sender =
    @MainActor (WorkspaceTabID, PaneContentID, UUID, UInt64?, String?) async throws -> String

  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  /// The tab and the pane to connect next to: the context's, else the selected tab's.
  let target: @MainActor (ActionContextSnapshot) -> (tabID: WorkspaceTabID, source: PaneContentID)?
  let isPresent: @MainActor (PaneContentID, WorkspaceTabID) -> Bool
  /// Called at the click. The guard it returns is asked after the pane arrived.
  let focusGuard: @MainActor (WorkspaceTabID) -> TerminalLinkOpener.FocusGuard
  /// The window is the one the action came from.
  let focus: @MainActor (PaneContentID, WorkspaceTabID, _ focusedWindowID: String?) -> Void
  /// Shows the profile's new last-launch time.
  let refreshProfiles: @MainActor () -> Void
  let layoutChanges: LayoutChangeSignal
  var paneWait: Duration = .seconds(3)

  private static let actionID: ActionID = "ssh.connect_profile"

  /// Returns when the pane is here. A refusal comes back as the action's `unavailable`.
  func connect(
    profileID: UUID, expectedRevision: UInt64?, cwd: String? = nil, context: ActionContextSnapshot
  ) async -> ActionDispatchResult {
    guard let send = sender() else {
      return Self.unavailable("The session is not available.", code: "session_unavailable")
    }
    guard let target = target(context) else {
      return Self.unavailable("Workspace tab is no longer available.", code: "missing_workspace_tab")
    }
    let mayFocus = focusGuard(target.tabID)
    let paneID: String
    do {
      paneID = try await send(target.tabID, target.source, profileID, expectedRevision, cwd)
    } catch {
      return Self.result(for: error)
    }
    refreshProfiles()
    let pane = PaneContentID(paneID)
    guard
      await layoutChanges.wait(timeout: paneWait, until: { isPresent(pane, target.tabID) })
    else { return Self.unavailable("The SSH pane has not appeared yet. It may still arrive.", code: "pane_not_arrived") }
    if mayFocus() { focus(pane, target.tabID, context.focusedWindowID) }
    return .succeeded(
      ActionDispatchReceipt(actionID: Self.actionID, details: ["pane_id": .string(paneID)]))
  }

  /// A refusal is the server's answer; anything else means the command's outcome is not known.
  private static func result(for error: Error) -> ActionDispatchResult {
    switch error {
    case ServerServiceError.remote(let code, _), ServerServiceError.remoteWithPhase(let code, _, _):
      return unavailable("The SSH connection was refused.", code: code)
    default:
      let code = TerminalLinkOpener.reason(error)
      let message = "The server did not confirm the connection. Check for a new pane before you retry."
      return .failed(
        ActionDispatchFailure(
          message: message,
          diagnostic: ActionDispatchDiagnostic(
            actionID: actionID, domain: .ssh, severity: .error, recovery: .retryable,
            message: message, diagnosticCode: code)))
    }
  }

  private static func unavailable(_ reason: String, code: String) -> ActionDispatchResult {
    .unavailable(ActionUnavailable(reason: reason, diagnosticCode: code))
  }

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { tabID, source, profileID, revision, cwd in
      try await commands.connectSSHProfile(
        tabID: tabID.rawValue, sourcePaneID: source.rawValue, profileID: profileID,
        expectedRevision: revision, cwd: cwd)
    }
  }

  /// The context's tab (else the selected one) and the pane to connect next to: the context's
  /// selected pane, else the tab's selected pane, else its first.
  static func target(
    _ context: ActionContextSnapshot, in workspaceStore: WorkspaceStore
  ) -> (tabID: WorkspaceTabID, source: PaneContentID)? {
    let tab: WorkspaceTabRecord?
    if let tabID = context.workspaceTab?.id {
      tab = workspaceStore.workspace(containingTabID: tabID)?.tabStore.tabs
        .first(where: { $0.id == tabID })
    } else {
      tab = workspaceStore.selectedTabStore.selectedTab
    }
    guard let tab,
      let source = context.selectedPane?.id ?? tab.focusState.selectedPaneContentID
        ?? tab.paneContents.first?.id
    else { return nil }
    return (tab.id, source)
  }
}

extension IbudoRuntime {
  func sshProfileConnector(refreshProfiles: @escaping @MainActor () -> Void) -> SSHProfileConnector {
    let lookup = TerminalLinkOpener.store(workspaceStore)
    return SSHProfileConnector(
      sender: { [weak self] in
        SSHProfileConnector.sender(
          for: self?.sessionCommandsForTesting
            ?? self?.sessionPersistenceCoordinator?.serverSessionPersistence?.sessionCommands)
      },
      target: { [weak self] context in
        self.flatMap { SSHProfileConnector.target(context, in: $0.workspaceStore) }
      },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      focusGuard: { [weak self] tabID in self?.terminalLinkFocusGuard(in: tabID) ?? { false } },
      focus: { [weak self] paneID, tabID, window in
        guard let self, let context = actionContext(tabID: tabID, focusedWindowID: window) else {
          return
        }
        _ = focusPaneKeyboardOwner(
          paneID, tabID: tabID, context: context, reason: .paneFocusAction)
      },
      refreshProfiles: refreshProfiles, layoutChanges: layoutChanges)
  }
}

extension ForwardedWorkspaceGraph {
  func sshProfileConnector() -> SSHProfileConnector {
    let lookup = TerminalLinkOpener.store(workspaceStore)
    return SSHProfileConnector(
      sender: { [weak self] in SSHProfileConnector.sender(for: self?.sessionWriter.sessionCommands) },
      target: { [weak self] context in
        self.flatMap { SSHProfileConnector.target(context, in: $0.workspaceStore) }
      },
      isPresent: { paneID, tabID in lookup.record(paneID, tabID) != nil },
      focusGuard: { [weak self] tabID in self?.terminalLinkFocusGuard(in: tabID) ?? { false } },
      focus: { [weak self] paneID, tabID, _ in _ = self?.claimFocus(paneID, in: tabID) },
      refreshProfiles: { [weak self] in self?.panels.refreshProfiles() },
      layoutChanges: layoutChanges)
  }
}
