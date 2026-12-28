import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// What a new terminal pane needs from the session stream. The owner Mac and a viewer build it from
/// their own stream.
struct PaneCreation {
  typealias Sender =
    @MainActor (
      WorkspaceTabID, PaneContentID, PaneCreatePlacement, _ cwd: String?, _ program: String?
    ) async throws -> PaneContentID

  /// Nil when the session stream is not available.
  let sender: @MainActor () -> Sender?
  /// Called at the action. The guard it returns is asked once the pane arrived.
  let focusGuard: @MainActor (WorkspaceTabID) -> TerminalLinkOpener.FocusGuard
  let layoutChanges: LayoutChangeSignal
  var failed: @MainActor (PaneContentID, String) -> Void = TerminalLinkOpener.logFailure
  var paneWait: Duration = .seconds(3)

  /// The sender of a stream's command channel.
  static func sender(for commands: ServerSessionCommands?) -> Sender? {
    guard let commands else { return nil }
    return { tabID, source, placement, cwd, program in
      PaneContentID(
        try await commands.createPane(
          tabID: tabID.rawValue, sourcePaneID: source.rawValue, placement: placement, cwd: cwd,
          program: program))
    }
  }
}

/// New terminal pane, split right and split down: the server makes the pane and the rows come back
/// on the session stream, so nothing here changes the store. This Mac waits for the pane to arrive,
/// then takes the keyboard if the action still owns it.
@MainActor
extension PaneActionHandlers {
  private struct Refused: Error { let result: ActionDispatchResult }

  private struct CreationRequest {
    let actionID: ActionID
    let placement: PaneCreatePlacement
    let cwd: String?
    let program: String?
    let tabID: WorkspaceTabID
    let source: PaneContentID
    let context: ActionContextSnapshot
    let send: PaneCreation.Sender
    let mayFocus: TerminalLinkOpener.FocusGuard
    let creation: PaneCreation
  }

  /// Returns once the pane is in the store. A refusal comes back as the action's `unavailable`.
  static func createPane(
    actionID: ActionID, placement: PaneCreatePlacement, cwd: String?, program: String?,
    target: PaneActionTarget, context: ActionContextSnapshot, store: WorkspaceTabStore,
    creation: PaneCreation?, claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
  ) async -> ActionDispatchResult {
    do {
      return await run(
        try prepare(actionID, placement, cwd, program, target, context, creation), store: store,
        claimPaneKeyboardFocus: claimPaneKeyboardFocus)
    } catch {
      return (error as? Refused)?.result ?? .unavailable(unavailable(TerminalLinkOpener.reason(error)))
    }
  }

  /// For callers that cannot wait: what can be checked at once is returned, and the creation goes
  /// on in the background. A refusal that comes later is reported.
  static func startCreatePane(
    actionID: ActionID, placement: PaneCreatePlacement, cwd: String?, target: PaneActionTarget,
    context: ActionContextSnapshot, store: WorkspaceTabStore, creation: PaneCreation?,
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
  ) -> ActionDispatchResult {
    let request: CreationRequest
    do {
      request = try prepare(actionID, placement, cwd, nil, target, context, creation)
    } catch {
      return (error as? Refused)?.result ?? .unavailable(unavailable(TerminalLinkOpener.reason(error)))
    }
    Task { @MainActor in
      if case .unavailable(let unavailable) = await run(
        request, store: store, claimPaneKeyboardFocus: claimPaneKeyboardFocus)
      {
        request.creation.failed(request.source, unavailable.diagnosticCode)
        if unavailable.diagnosticCode == "folder_missing" {
          // Its reason names the folder.
          GestureFailurePresenter.report(unavailable.diagnosticCode, unavailable.reason)
        } else {
          GestureFailurePresenter.report(unavailable.diagnosticCode)
        }
      }
    }
    return succeeded(actionID)
  }

  private static func prepare(
    _ actionID: ActionID, _ placement: PaneCreatePlacement, _ cwd: String?, _ program: String?,
    _ target: PaneActionTarget, _ context: ActionContextSnapshot, _ creation: PaneCreation?
  ) throws -> CreationRequest {
    guard let tabID = target.tabID else { throw refused("missing_workspace_tab") }
    guard let source = target.paneID else { throw refused("missing_focused_pane") }
    guard let creation, let send = creation.sender() else { throw refused("session_unavailable") }
    return CreationRequest(
      actionID: actionID, placement: placement, cwd: cwd, program: program, tabID: tabID,
      source: source, context: context, send: send, mayFocus: creation.focusGuard(tabID),
      creation: creation)
  }

  private static func run(
    _ request: CreationRequest, store: WorkspaceTabStore,
    claimPaneKeyboardFocus: PaneKeyboardFocusClaimer?
  ) async -> ActionDispatchResult {
    let created: PaneContentID
    do {
      created = try await request.send(
        request.tabID, request.source, request.placement, request.cwd, request.program)
    } catch {
      return .unavailable(unavailable(TerminalLinkOpener.reason(error), cwd: request.cwd))
    }
    guard
      await request.creation.layoutChanges.wait(
        timeout: request.creation.paneWait,
        until: { paneRecord(created, in: request.tabID, store: store) != nil })
    else { return .unavailable(unavailable("pane_not_arrived")) }
    // The receipt names the pane, so a caller need not guess it from what changed in the tab.
    let receipt = ActionDispatchResult.succeeded(
      ActionDispatchReceipt(
        actionID: request.actionID, details: ["pane_id": .string(created.rawValue)]))
    guard request.mayFocus(), let claimPaneKeyboardFocus else { return receipt }
    let claim = claimPaneKeyboardFocus(request.tabID, created, request.context, .paneFocusAction)
    if case .succeeded = claim { return receipt }
    return claim
  }

  private static func refused(_ code: String) -> Refused {
    Refused(result: .unavailable(unavailable(code)))
  }

  private static func unavailable(_ code: String, cwd: String? = nil) -> ActionUnavailable {
    ActionUnavailable(
      reason: GestureFailurePresenter.creationReason(code, cwd: cwd)
        ?? "The pane could not be created.",
      diagnosticCode: code)
  }
}
