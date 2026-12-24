import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import os

/// Renaming and reordering go to the server as one command. The changed row comes back on the
/// session stream and updates the store, so no handler changes the store itself. The owner Mac and
/// a viewer use the same sender, built from the commands channel of their stream.
enum TitleOrderCommand: Equatable {
  case renamePane(PaneContentID, title: String)
  case clearPaneTitle(PaneContentID)
  case renameTab(WorkspaceTabID, title: String)
  case clearTabTitle(WorkspaceTabID)
  case reorderTab(WorkspaceTabID, before: WorkspaceTabID?)
  case renameWorkspace(WorkspaceID, name: String)
}

typealias TitleOrderSender = @MainActor (TitleOrderCommand) async throws -> Void

/// What a handler decided about a request, before anything is sent.
enum TitleOrderPreparation {
  case refused(ActionDispatchResult)
  /// Nothing to send: the request would change nothing, or another route already answered it.
  case done(ActionDispatchResult)
  /// `sent` runs once the server accepted the command.
  case send(TitleOrderCommand, sent: (@MainActor () -> Void)? = nil)
}

typealias TitleOrderPrepare = @MainActor (ActionRequest, ActionContextSnapshot) -> TitleOrderPreparation

@MainActor
extension TitleOrderCommand {
  private static let logger = Logger(subsystem: "com.ibudo.app", category: "TitleOrder")

  static func sender(for commands: ServerSessionCommands?) -> TitleOrderSender? {
    guard let commands else { return nil }
    return { command in
      switch command {
      case .renamePane(let paneID, let title): try await commands.renamePane(paneID.rawValue, title: title)
      case .clearPaneTitle(let paneID): try await commands.clearPaneTitle(paneID.rawValue)
      case .renameTab(let tabID, let title): try await commands.renameTab(tabID.rawValue, title: title)
      case .clearTabTitle(let tabID): try await commands.clearTabTitle(tabID.rawValue)
      case .reorderTab(let tabID, let before):
        try await commands.reorderTab(tabID.rawValue, before: before?.rawValue)
      case .renameWorkspace(let id, let name): try await commands.renameWorkspace(id.rawValue, name: name)
      }
    }
  }

  /// The sync handler and the async handler of one action, sharing `prepare`. The async one answers
  /// after the server replied, so a caller that waits sees a refusal. The sync one is for UI
  /// callbacks: it starts the command and reports a late refusal.
  static func handlers(
    prepare: @escaping TitleOrderPrepare, sender: @escaping @MainActor () -> TitleOrderSender?
  ) -> (sync: ActionHandler, async: AsyncActionHandler) {
    let sync: ActionHandler = { request, context, _ in
      guard Thread.isMainThread else {
        return .unavailable(
          ActionUnavailable(
            reason: "Actions must run on the main thread.", diagnosticCode: "off_main_thread"))
      }
      return MainActor.assumeIsolated {
        switch prepare(request, context) {
        case .refused(let result), .done(let result): return result
        case .send(let command, let sent):
          guard let send = sender() else { return unavailable(code: "session_unavailable") }
          Task { @MainActor in
            do {
              try await send(command)
              sent?()
            } catch {
              let code = TerminalLinkOpener.reason(error)
              logger.notice("title_order.failed code=\(code, privacy: .public)")
              GestureFailurePresenter.report(code)
            }
          }
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        }
      }
    }
    let async: AsyncActionHandler = { request, context, _, _ in
      switch prepare(request, context) {
      case .refused(let result), .done(let result): return result
      case .send(let command, let sent):
        guard let send = sender() else { return unavailable(code: "session_unavailable") }
        do { try await send(command) } catch {
          let code = TerminalLinkOpener.reason(error)
          switch error {
          case ServerServiceError.remote, ServerServiceError.remoteWithPhase:
            return unavailable(code: code, reason: "The server refused the change: \(code).")
          default:
            return unavailable(
              code: code, reason: "The server did not confirm the change: \(code). It may still apply.")
          }
        }
        sent?()
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    }
    return (sync, async)
  }

  private static func unavailable(
    code: String, reason: String = "The session stream is not available."
  ) -> ActionDispatchResult {
    .unavailable(ActionUnavailable(reason: reason, diagnosticCode: code))
  }
}
