import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime

@MainActor
extension WorkspaceTabActionHandlers {
  static func storeBacked(_ store: WorkspaceTabStore) -> WorkspaceTabActionHandlers {
    WorkspaceTabActionHandlers(
      create: createHandler(store),
      select: selectHandler(store),
      rename: renameHandler(store),
      close: closeHandler(store)
    )
  }

  private static func createHandler(_ store: WorkspaceTabStore) -> ActionHandler {
    { _, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: "workspace_tab.create")
      }

      return MainActor.assumeIsolated {
        _ = store.createTab()
        return succeeded("workspace_tab.create")
      }
    }
  }

  private static func selectHandler(_ store: WorkspaceTabStore) -> ActionHandler {
    { request, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: "workspace_tab.select")
      }
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return missingPayloadFailure(
          actionID: "workspace_tab.select",
          message: "Missing workspace tab ID.",
          diagnosticCode: "missing_workspace_tab_id"
        )
      }

      return MainActor.assumeIsolated {
        switch store.selectTab(WorkspaceTabID(id)) {
        case .selected:
          return succeeded("workspace_tab.select")
        case .notFound:
          return workspaceTabNotFound()
        }
      }
    }
  }

  private static func renameHandler(_ store: WorkspaceTabStore) -> ActionHandler {
    { request, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: "workspace_tab.rename")
      }
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return missingPayloadFailure(
          actionID: "workspace_tab.rename",
          message: "Missing workspace tab ID.",
          diagnosticCode: "missing_workspace_tab_id"
        )
      }
      guard let title = payloadString("title", in: request) else {
        return missingPayloadFailure(
          actionID: "workspace_tab.rename",
          message: "Missing workspace tab title.",
          diagnosticCode: "missing_workspace_tab_title"
        )
      }

      return MainActor.assumeIsolated {
        switch store.renameTab(WorkspaceTabID(id), title: title) {
        case .renamed:
          return succeeded("workspace_tab.rename")
        case .invalidTitle:
          return .unavailable(
            ActionUnavailable(
              reason: "Workspace tab title cannot be empty.",
              diagnosticCode: "invalid_workspace_tab_title"
            ))
        case .notFound:
          return workspaceTabNotFound()
        }
      }
    }
  }

  private static func closeHandler(_ store: WorkspaceTabStore) -> ActionHandler {
    { request, _ in
      guard Thread.isMainThread else {
        return offMainThreadFailure(actionID: "workspace_tab.close")
      }
      guard let id = payloadString("workspace_tab_id", in: request) else {
        return missingPayloadFailure(
          actionID: "workspace_tab.close",
          message: "Missing workspace tab ID.",
          diagnosticCode: "missing_workspace_tab_id"
        )
      }

      return MainActor.assumeIsolated {
        switch store.closeTab(WorkspaceTabID(id)) {
        case .closed:
          return succeeded("workspace_tab.close")
        case .lastTabRejected:
          return .unavailable(
            ActionUnavailable(
              reason: "Cannot close the last workspace tab.",
              diagnosticCode: "last_workspace_tab"
            ))
        case .notFound:
          return workspaceTabNotFound()
        }
      }
    }
  }

  private nonisolated static func payloadString(
    _ key: String,
    in request: ActionRequest
  ) -> String? {
    guard case .string(let value)? = request.payload[key] else {
      return nil
    }
    return value
  }

  private nonisolated static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private nonisolated static func workspaceTabNotFound() -> ActionDispatchResult {
    .unavailable(
      ActionUnavailable(
        reason: "Workspace tab was not found.",
        diagnosticCode: "workspace_tab_not_found"
      ))
  }

  private nonisolated static func offMainThreadFailure(actionID: ActionID) -> ActionDispatchResult {
    missingPayloadFailure(
      actionID: actionID,
      message: "Workspace tab actions must run on the main thread.",
      diagnosticCode: "workspace_tab_runtime_off_main_thread"
    )
  }

  private nonisolated static func missingPayloadFailure(
    actionID: ActionID,
    message: String,
    diagnosticCode: String
  ) -> ActionDispatchResult {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: actionID,
          domain: .system,
          severity: .error,
          recovery: .needsUserAction,
          message: message,
          diagnosticCode: diagnosticCode
        )
      ))
  }
}
