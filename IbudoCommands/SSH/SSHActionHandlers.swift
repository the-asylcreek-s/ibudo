import Foundation
import IbudoCore

public struct SSHActionHandlers: Sendable {
  public let reconnectPaneAvailability: ActionAvailabilityEvaluator
  public let reconnectPane: AsyncActionHandler
  public let retryRemoteHelperAvailability: ActionAvailabilityEvaluator
  public let retryRemoteHelper: ActionHandler
  public let uploadFilesAvailability: ActionAvailabilityEvaluator
  public let uploadFiles: ActionHandler
  public let profileActions: SSHProfileActionHandlers
  public let secretInsertionActions: SSHSecretInsertionActionHandlers
  public let importOpenSSHConfigAvailability: ActionAvailabilityEvaluator
  public let importOpenSSHConfig:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let startTransfer: AsyncActionHandler?
  public let cancelTransfer: AsyncActionHandler?
  public let transferStatus: AsyncActionHandler?
  public let previewOpenSSHImport: AsyncActionHandler?
  public let applyOpenSSHImport: AsyncActionHandler?
  public let connectProfileAvailability: ActionAvailabilityEvaluator
  public let connectProfileAsync: AsyncActionHandler
  public let connectProfile:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    availability: @escaping ActionAvailabilityEvaluator = { _, _ in .available },
    importOpenSSHConfigAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
    },
    importOpenSSHConfig:
      @escaping @MainActor @Sendable (ActionContextSnapshot) -> ActionDispatchResult = { _ in
        .unavailable(
          ActionUnavailable(
            reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
      },
    startTransfer: AsyncActionHandler? = nil,
    cancelTransfer: AsyncActionHandler? = nil,
    transferStatus: AsyncActionHandler? = nil,
    previewOpenSSHImport: AsyncActionHandler? = nil,
    applyOpenSSHImport: AsyncActionHandler? = nil,
    reconnectPaneAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
    },
    reconnectPane: @escaping AsyncActionHandler = { _, _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
    },
    retryRemoteHelperAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
    },
    retryRemoteHelper: @escaping ActionHandler = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
    },
    uploadFilesAvailability: @escaping ActionAvailabilityEvaluator = { _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
    },
    uploadFiles: @escaping ActionHandler = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
    },
    profileActions: SSHProfileActionHandlers = .unavailable,
    secretInsertionActions: SSHSecretInsertionActionHandlers = .unavailable,
    connectProfileAsync:
      @escaping @MainActor @Sendable (UUID, UInt64?, String?, ActionContextSnapshot) async ->
      ActionDispatchResult = { _, _, _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
      }
  ) {
    self.reconnectPaneAvailability = reconnectPaneAvailability
    self.reconnectPane = reconnectPane
    self.retryRemoteHelperAvailability = retryRemoteHelperAvailability
    self.retryRemoteHelper = retryRemoteHelper
    self.uploadFilesAvailability = uploadFilesAvailability
    self.uploadFiles = uploadFiles
    self.profileActions = profileActions
    self.secretInsertionActions = secretInsertionActions
    self.startTransfer = startTransfer
    self.cancelTransfer = cancelTransfer
    self.transferStatus = transferStatus
    self.previewOpenSSHImport = previewOpenSSHImport
    self.applyOpenSSHImport = applyOpenSSHImport
    self.importOpenSSHConfigAvailability = importOpenSSHConfigAvailability
    self.importOpenSSHConfig = { request, context in
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id,
            "SSH import must start on the main thread.",
            "ssh_off_main_thread"
          ))
      }
      return MainActor.assumeIsolated { importOpenSSHConfig(context) }
    }
    self.connectProfileAvailability = availability
    self.connectProfileAsync = { request, context, _, _ in
      guard let profileID = Self.profileID(from: request) else {
        return .failed(
          Self.failure(request.id, "SSH profile ID is invalid.", "ssh_invalid_profile_id")
        )
      }
      let revision: UInt64?
      do {
        revision = try Self.expectedRevision(from: request)
      } catch {
        return .failed(
          Self.failure(request.id, "SSH profile revision is invalid.", "ssh_invalid_revision")
        )
      }
      var cwd: String?
      if case .string(let folder) = request.payload["cwd"] { cwd = folder }
      return await connectProfileAsync(profileID, revision, cwd, context)
    }
    self.connectProfile = { request, _ in
      guard Self.profileID(from: request) != nil else {
        return .failed(
          Self.failure(request.id, "SSH profile ID is invalid.", "ssh_invalid_profile_id")
        )
      }
      return .unavailable(Self.unavailableProfile())
    }
  }

  private static func profileID(from request: ActionRequest) -> UUID? {
    guard case .string(let rawProfileID) = request.payload["profile_id"] else {
      return nil
    }
    return UUID(uuidString: rawProfileID)
  }

  /// The revision the user saw. Nil means the current one.
  private static func expectedRevision(from request: ActionRequest) throws -> UInt64? {
    guard request.payload["expected_revision"] != nil else { return nil }
    return try SSHProfileActionHandlers.actionRevision(from: request).rawValue
  }

  public static let unavailable = SSHActionHandlers(
    availability: { _, _ in .unavailable(unavailableRuntime()) }
  )

  private static func succeeded(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private static func unavailableRuntime() -> ActionUnavailable {
    ActionUnavailable(
      reason: "SSH runtime is not available.",
      diagnosticCode: "missing_ssh_runtime"
    )
  }

  private static func unavailableProfile() -> ActionUnavailable {
    ActionUnavailable(
      reason: "SSH profile is unavailable.",
      diagnosticCode: "ssh_profile_unavailable"
    )
  }

  private static func failure(
    _ actionID: ActionID,
    _ message: String,
    _ diagnosticCode: String
  ) -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: message,
      diagnostic: ActionDispatchDiagnostic(
        actionID: actionID,
        domain: .ssh,
        severity: .error,
        recovery: .needsUserAction,
        message: message,
        diagnosticCode: diagnosticCode
      )
    )
  }
}
