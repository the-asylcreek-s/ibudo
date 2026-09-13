import Foundation
import IbudoCore

public enum FileTreeActionResult: Equatable, Sendable {
  case succeeded
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

public struct FileTreeActionTarget: Equatable, Sendable {
  public let actionID: ActionID
  public let path: String?
  public let rootPath: String?
  public let remoteRootID: String?

  public init(actionID: ActionID, path: String? = nil, rootPath: String? = nil, remoteRootID: String? = nil) {
    self.actionID = actionID
    self.path = path
    self.rootPath = rootPath
    self.remoteRootID = remoteRootID
  }
}

public struct FileTreeActionHandlers: Sendable {
  public let refreshAvailability: ActionAvailabilityEvaluator
  public let refresh: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let openPreviewAvailability: ActionAvailabilityEvaluator
  public let openPreview: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let copyPathAvailability: ActionAvailabilityEvaluator
  public let copyPath: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let copyRelativePathAvailability: ActionAvailabilityEvaluator
  public let copyRelativePath:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let revealInFinderAvailability: ActionAvailabilityEvaluator
  public let revealInFinder:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let openExternallyAvailability: ActionAvailabilityEvaluator
  public let openExternally:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let toggleDotfilesAvailability: ActionAvailabilityEvaluator
  public let toggleDotfiles:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let toggleNoiseAvailability: ActionAvailabilityEvaluator
  public let toggleNoise: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    availability: @escaping ActionAvailabilityEvaluator = Self.activeRootAvailability,
    toggleAvailability: @escaping ActionAvailabilityEvaluator = Self.activeFilesPanelAvailability,
    refresh:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult,
    openPreview:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult =
      { _, _ in .unavailable(unavailableRuntime()) },
    copyPath:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult,
    copyRelativePath:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult,
    revealInFinder:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult,
    openExternally:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult,
    toggleDotfiles:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult,
    toggleNoise:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult
  ) {
    refreshAvailability = availability
    self.refresh = Self.dispatchOptionalPath(action: refresh)
    openPreviewAvailability = availability
    self.openPreview = Self.dispatchRequiredPathWithOptionalRoot(action: openPreview)
    copyPathAvailability = availability
    self.copyPath = Self.dispatchRequiredPath(action: copyPath)
    copyRelativePathAvailability = availability
    self.copyRelativePath = Self.dispatchRequiredPathAndRoot(action: copyRelativePath)
    revealInFinderAvailability = availability
    self.revealInFinder = Self.dispatchRequiredPath(action: revealInFinder)
    openExternallyAvailability = availability
    self.openExternally = Self.dispatchRequiredPath(action: openExternally)
    toggleDotfilesAvailability = toggleAvailability
    self.toggleDotfiles = Self.dispatchNoPayload(action: toggleDotfiles)
    toggleNoiseAvailability = toggleAvailability
    self.toggleNoise = Self.dispatchNoPayload(action: toggleNoise)
  }

  public static let unavailable = FileTreeActionHandlers(
    availability: { _, _ in .unavailable(unavailableRuntime()) },
    toggleAvailability: { _, _ in .unavailable(unavailableRuntime()) },
    refresh: { _, _ in .unavailable(unavailableRuntime()) },
    openPreview: { _, _ in .unavailable(unavailableRuntime()) },
    copyPath: { _, _ in .unavailable(unavailableRuntime()) },
    copyRelativePath: { _, _ in .unavailable(unavailableRuntime()) },
    revealInFinder: { _, _ in .unavailable(unavailableRuntime()) },
    openExternally: { _, _ in .unavailable(unavailableRuntime()) },
    toggleDotfiles: { _, _ in .unavailable(unavailableRuntime()) },
    toggleNoise: { _, _ in .unavailable(unavailableRuntime()) }
  )

  public static func activeRootAvailability(
    _ request: ActionRequest, _ context: ActionContextSnapshot
  ) -> ActionAvailability {
    guard let pane = context.lastTerminalLikePane,
      let resolved = pane.resolvedTerminalContext, resolved.paneKind == .sshTerminal
    else { return activeLocalRootAvailability(request, context) }
    if request.id == "file_tree.reveal_in_finder" || request.id == "file_tree.open_externally" {
      return .hidden(remoteUnavailable())
    }
    guard context.selectedPane?.id == pane.id || context.selectedPane?.kind == .filePreview,
      let root = resolved.contextTarget.path, SSHRemoteFilesRequest.isValidPath(root),
      resolved.contextTarget.remoteCapabilitySessionID != nil,
      resolved.contextTarget.remoteTool != nil || resolved.remoteCWD?.trust == .reported
    else { return .unavailable(remoteUnavailable()) }
    return activeFilesPanelAvailability(request, context)
  }

  public static func activeLocalRootAvailability(
    _ request: ActionRequest,
    _ context: ActionContextSnapshot
  ) -> ActionAvailability {
    switch activeFilesPanelAvailability(request, context) {
    case .available:
      break
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .hidden(let unavailable):
      return .hidden(unavailable)
    }

    guard let pane = context.lastTerminalLikePane, let resolved = pane.resolvedTerminalContext
    else {
      return .unavailable(missingLocalRoot())
    }

    guard resolved.paneKind != .sshTerminal, resolved.remoteCWD == nil, pane.remoteCWD == nil else {
      return .unavailable(remoteUnavailable())
    }

    guard let localCWD = resolved.localCWD ?? pane.localCWD else {
      return .unavailable(missingLocalRoot())
    }

    do {
      _ = try FileTreePolicy.validateLocalAbsolutePath(localCWD)
      return .available
    } catch FileTreePathValidationError.remotePath {
      return .unavailable(remoteUnavailable())
    } catch {
      return .unavailable(missingLocalRoot())
    }
  }

  public static func activeFilesPanelAvailability(
    _: ActionRequest,
    _ context: ActionContextSnapshot
  ) -> ActionAvailability {
    guard context.activePanelMode == .files else {
      return .unavailable(inactiveFilesPanel())
    }
    return .available
  }

  private static func remoteRootID(_ request: ActionRequest) -> String? {
    guard case .string(let token) = request.payload["remote_root_id"] else { return nil }
    return token
  }

  private static func dispatchOptionalPath(
    action:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    { request, context in
      let path: String?
      switch request.payload["path"] {
      case .string(let value):
        path = value
      case nil:
        path = nil
      default:
        return .failed(invalidPayload(request.id))
      }
      return dispatch(
        request.id, context, FileTreeActionTarget(actionID: request.id, path: path, remoteRootID: remoteRootID(request)), action)
    }
  }

  private static func dispatchRequiredPath(
    action:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    { request, context in
      guard case .string(let path) = request.payload["path"], !path.isEmpty else {
        return .failed(invalidPayload(request.id))
      }
      return dispatch(
        request.id, context, FileTreeActionTarget(actionID: request.id, path: path, remoteRootID: remoteRootID(request)), action)
    }
  }

  private static func dispatchRequiredPathAndRoot(
    action:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    { request, context in
      guard
        case .string(let path) = request.payload["path"],
        case .string(let rootPath) = request.payload["root_path"],
        !path.isEmpty,
        !rootPath.isEmpty
      else {
        return .failed(invalidPayload(request.id))
      }
      return dispatch(
        request.id,
        context,
        FileTreeActionTarget(actionID: request.id, path: path, rootPath: rootPath, remoteRootID: remoteRootID(request)),
        action
      )
    }
  }

  private static func dispatchRequiredPathWithOptionalRoot(
    action:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    { request, context in
      guard case .string(let path) = request.payload["path"], !path.isEmpty else {
        return .failed(invalidPayload(request.id))
      }
      let rootPath: String?
      switch request.payload["root_path"] {
      case .string(let value):
        rootPath = value
      case nil:
        rootPath = nil
      default:
        return .failed(invalidPayload(request.id))
      }
      return dispatch(
        request.id,
        context,
        FileTreeActionTarget(actionID: request.id, path: path, rootPath: rootPath, remoteRootID: remoteRootID(request)),
        action
      )
    }
  }

  private static func dispatchNoPayload(
    action:
      @escaping @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) ->
      FileTreeActionResult
  ) -> @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult {
    { request, context in
      dispatch(request.id, context, FileTreeActionTarget(actionID: request.id), action)
    }
  }

  private static func dispatch(
    _ actionID: ActionID,
    _ context: ActionContextSnapshot,
    _ target: FileTreeActionTarget,
    _ action:
      @MainActor @Sendable (FileTreeActionTarget, ActionContextSnapshot) -> FileTreeActionResult
  ) -> ActionDispatchResult {
    guard Thread.isMainThread else {
      return .failed(
        failure(
          actionID, "File tree actions must run on the main thread.", "file_tree_off_main_thread"))
    }
    switch MainActor.assumeIsolated({ action(target, context) }) {
    case .succeeded:
      return .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .failed(let failure):
      return .failed(failure)
    }
  }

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

  private static func invalidPayload(_ actionID: ActionID) -> ActionDispatchFailure {
    failure(actionID, "File tree action payload is invalid.", "invalid_file_tree_action_payload")
  }

  public static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "File tree runtime is not available.",
      diagnosticCode: "missing_file_tree_runtime"
    )
  }

  private static func inactiveFilesPanel() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The Files panel is not active.",
      diagnosticCode: "inactive_file_tree_panel"
    )
  }

  private static func missingLocalRoot() -> ActionUnavailable {
    ActionUnavailable(
      reason: "No local Files panel root is available.",
      diagnosticCode: "missing_file_tree_root"
    )
  }

  private static func remoteUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Authenticated remote context is unavailable.",
      diagnosticCode: "remote_file_tree_unavailable"
    )
  }
}
