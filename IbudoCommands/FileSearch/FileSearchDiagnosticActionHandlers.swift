import Foundation
import IbudoCore

public enum FileSearchDiagnosticActionResult: Equatable, Sendable {
  case succeeded
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

public struct FileSearchDiagnosticActionTarget: Equatable, Sendable {
  public let actionID: ActionID
  public let rootPath: String

  public init(actionID: ActionID, rootPath: String) {
    self.actionID = actionID
    self.rootPath = rootPath
  }
}

public struct FileSearchDiagnosticActionHandlers: Sendable {
  public let rebuildIndexesAvailability: ActionAvailabilityEvaluator
  public let rebuildIndexes:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let resetFileSearchIndexAvailability: ActionAvailabilityEvaluator
  public let resetFileSearchIndex:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    storageAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    rebuildIndexes:
      @escaping @Sendable (FileSearchDiagnosticActionTarget, ActionContextSnapshot) ->
      FileSearchDiagnosticActionResult,
    resetFileSearchIndex:
      @escaping @Sendable (FileSearchDiagnosticActionTarget, ActionContextSnapshot) ->
      FileSearchDiagnosticActionResult
  ) {
    rebuildIndexesAvailability = Self.availability(storageAvailability: storageAvailability)
    self.rebuildIndexes = Self.dispatch(action: rebuildIndexes)
    resetFileSearchIndexAvailability = Self.availability(storageAvailability: storageAvailability)
    self.resetFileSearchIndex = Self.dispatch(action: resetFileSearchIndex)
  }

  public static let unavailable = FileSearchDiagnosticActionHandlers(
    storageAvailability: { _, _ in .unavailable(unavailableStorage()) },
    rebuildIndexes: { _, _ in .unavailable(unavailableStorage()) },
    resetFileSearchIndex: { _, _ in .unavailable(unavailableStorage()) }
  )

  public static func failure(
    _ actionID: ActionID,
    _ message: String,
    _ diagnosticCode: String,
    recovery: RecoveryKind = .needsUserAction
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .fileTree,
        severity: .error,
        recovery: recovery,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }

  private static func availability(
    storageAvailability: @escaping ActionAvailabilityEvaluator
  ) -> ActionAvailabilityEvaluator {
    { request, context in
      switch selectedLocalRoot(from: context) {
      case .available:
        return storageAvailability(request, context)
      case .unavailable(let unavailable):
        return .unavailable(unavailable)
      }
    }
  }

  private static func dispatch(
    action:
      @escaping @Sendable (FileSearchDiagnosticActionTarget, ActionContextSnapshot) ->
      FileSearchDiagnosticActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    { request, context in
      switch selectedLocalRoot(from: context) {
      case .available(let rootPath):
        let target = FileSearchDiagnosticActionTarget(actionID: request.id, rootPath: rootPath)
        switch action(target, context) {
        case .succeeded:
          return .succeeded(ActionDispatchReceipt(actionID: request.id))
        case .unavailable(let unavailable):
          return .unavailable(unavailable)
        case .failed(let failure):
          return .failed(failure)
        }
      case .unavailable(let unavailable):
        return .unavailable(unavailable)
      }
    }
  }

  private enum LocalRootSelection {
    case available(String)
    case unavailable(ActionUnavailable)
  }

  private static func selectedLocalRoot(
    from context: ActionContextSnapshot
  ) -> LocalRootSelection {
    guard let pane = context.lastTerminalLikePane, let resolved = pane.resolvedTerminalContext
    else {
      return .unavailable(missingRoot())
    }
    guard resolved.paneKind != .sshTerminal, resolved.remoteCWD == nil, pane.remoteCWD == nil else {
      return .unavailable(remoteUnavailable())
    }
    guard let localCWD = resolved.localCWD ?? pane.localCWD else {
      return .unavailable(missingRoot())
    }

    do {
      return .available(try FileTreePolicy.validateLocalAbsolutePath(localCWD))
    } catch FileTreePathValidationError.remotePath {
      return .unavailable(remoteUnavailable())
    } catch {
      return .unavailable(
        ActionUnavailable(
          reason: "The selected Files panel root is not a valid local absolute path.",
          diagnosticCode: "invalid_file_search_root"
        ))
    }
  }

  private static func missingRoot() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No local Files panel root is available for file search diagnostics.",
      diagnosticCode: "missing_file_search_root"
    )
  }

  private static func remoteUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "File search diagnostics are not available for remote terminal contexts.",
      diagnosticCode: "remote_file_search_unavailable"
    )
  }

  private static func unavailableStorage() -> ActionUnavailable {
    ActionUnavailable(
      reason: "File search storage is not available.",
      diagnosticCode: "missing_file_search_storage"
    )
  }
}
