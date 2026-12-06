import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// Closes a pane or a tab. The owner Mac and a viewer take the same path: the server decides
/// whether the user must confirm, edits the layout, and ends the terminal or SSH connection. This
/// Mac only sends the command and waits for the rows to leave the store.
@MainActor
struct PaneCloser {
  enum Target: Equatable, Sendable {
    case pane(PaneContentID, in: WorkspaceTabID)
    case tab(WorkspaceTabID)
  }

  typealias Sender = @MainActor (Target, _ acknowledged: Bool) async throws -> Void

  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  let isPresent: @MainActor (Target) -> Bool
  var presenceWait: Duration = .seconds(3)
  var pollInterval: Duration = .milliseconds(20)

  func close(
    pane paneID: PaneContentID, in tabID: WorkspaceTabID, confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    await run(.pane(paneID, in: tabID), confirmation: confirmation)
  }

  func closeTab(
    _ tabID: WorkspaceTabID, confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    await run(.tab(tabID), confirmation: confirmation)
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
    do {
      try await send(target, acknowledged)
    } catch {
      return Self.result(for: error, target: target)
    }
    guard await waitForRemoval(of: target) else {
      return unavailable("The close did not arrive.", code: "close_not_applied")
    }
    return .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  /// Tests the store itself: the reply and the batch that carries the removal leave the stream
  /// through different consumers.
  private func waitForRemoval(of target: Target) async -> Bool {
    let deadline = ContinuousClock.now + presenceWait
    while isPresent(target) {
      guard ContinuousClock.now < deadline, (try? await Task.sleep(for: pollInterval)) != nil
      else { return false }
    }
    return true
  }

  private func unavailable(_ reason: String, code: String) -> ActionDispatchResult {
    .unavailable(ActionUnavailable(reason: reason, diagnosticCode: code))
  }

  private static func actionID(for target: Target) -> ActionID {
    if case .tab = target { return "workspace_tab.close" }
    return "pane.close"
  }

  private static func result(for error: Error, target: Target) -> ActionDispatchResult {
    let code: String
    switch error {
    case ServerServiceError.remote(let remoteCode, _),
      ServerServiceError.remoteWithPhase(let remoteCode, _, _):
      code = remoteCode
    case ServerServiceError.timeout: code = "timeout"
    case ServerServiceError.disconnected: code = "disconnected"
    case ServerServiceError.staleIdentity: code = "stale_identity"
    default: code = String(describing: error)
    }
    let reason: String
    switch code {
    case "requires_confirmation":
      return .requiresConfirmation(prompt(for: target))
    case "last_pane_rejected": reason = "Cannot close the last pane."
    case "last_workspace_tab": reason = "Cannot close the last workspace tab."
    case "pane_not_found": reason = "Pane was not found."
    case "tab_not_found": reason = "Workspace tab was not found."
    case "timeout", "disconnected", "stale_identity":
      reason = "The close could not be confirmed. Try again."
    default: reason = "The close was refused."
    }
    return .unavailable(ActionUnavailable(reason: reason, diagnosticCode: code))
  }

  private static func prompt(for target: Target) -> ActionConfirmationPrompt {
    let subject: String
    switch target {
    case .pane(let paneID, _): subject = paneID.rawValue
    case .tab(let tabID): subject = tabID.rawValue
    }
    return ActionConfirmationPrompt(
      id: "terminal-close-\(subject)", title: "Close Terminal?",
      message: "This terminal is still running.", destructive: true)
  }

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { target, acknowledged in
      switch target {
      case .pane(let paneID, _):
        try await commands.closePane(paneID: paneID.rawValue, acknowledged: acknowledged)
      case .tab(let tabID):
        try await commands.closeTab(tabID: tabID.rawValue, acknowledged: acknowledged)
      }
    }
  }

  /// A pane's or tab's presence in one workspace store.
  static func isPresent(_ target: Target, in workspaceStore: WorkspaceStore) -> Bool {
    switch target {
    case .pane(let paneID, let tabID):
      return workspaceStore.workspace(containingTabID: tabID)?.tabStore.tabs
        .first(where: { $0.id == tabID })?.paneContents.contains(where: { $0.id == paneID })
        ?? false
    case .tab(let tabID):
      return workspaceStore.workspace(containingTabID: tabID) != nil
    }
  }
}
