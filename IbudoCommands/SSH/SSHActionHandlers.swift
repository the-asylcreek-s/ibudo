import Foundation
import IbudoCore

public enum SSHPaneCreationResult: Equatable, Sendable {
  case succeeded
  case created(PaneContentID)
  case unavailable(ActionUnavailable)
  case failed(ActionDispatchFailure)
}

public final class SSHProfileConnectionPreparation: @unchecked Sendable {
  private let lock = NSLock()
  private var outcome: SSHProfileResolutionOutcome?

  fileprivate init(_ outcome: SSHProfileResolutionOutcome) {
    self.outcome = outcome
  }

  fileprivate func take() -> SSHProfileResolutionOutcome? {
    lock.lock()
    defer { lock.unlock() }
    let value = outcome
    outcome = nil
    return value
  }
}

public struct SSHActionHandlers: Sendable {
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
  public let prepareConnectProfile:
    @Sendable (ActionRequest) async throws -> SSHProfileConnectionPreparation
  public let connectPreparedProfile:
    @Sendable (
      SSHProfileConnectionPreparation,
      ActionRequest,
      ActionContextSnapshot
    ) -> ActionDispatchResult
  public let connectProfile:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

  public init(
    resolveProfileIdentity:
      @escaping @Sendable (UUID) async throws -> SSHPaneLaunchIdentity? = { _ in nil },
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
    createPaneIdentity:
      @escaping @MainActor @Sendable (SSHPaneLaunchIdentity, ActionContextSnapshot) ->
      SSHPaneCreationResult = { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
      }
  ) {
    self.retryRemoteHelperAvailability = retryRemoteHelperAvailability
    self.retryRemoteHelper = retryRemoteHelper
    self.uploadFilesAvailability = uploadFilesAvailability
    self.uploadFiles = uploadFiles
    self.profileActions = profileActions
    self.secretInsertionActions = secretInsertionActions
    self.prepareConnectProfile = { request in
      try Task.checkCancellation()
      guard let profileID = Self.profileID(from: request) else {
        return SSHProfileConnectionPreparation(.invalidProfileID)
      }
      let outcome: SSHProfileResolutionOutcome
      do {
        outcome = .resolved(try await resolveProfileIdentity(profileID))
      } catch {
        outcome = .failed
      }
      try Task.checkCancellation()
      return SSHProfileConnectionPreparation(outcome)
    }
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
    self.connectPreparedProfile = { preparation, request, context in
      guard Self.profileID(from: request) != nil else {
        return .failed(
          Self.failure(
            request.id,
            "SSH profile ID is invalid.",
            "ssh_invalid_profile_id"
          ))
      }

      guard let resolution = preparation.take() else {
        return .unavailable(Self.unavailableProfile())
      }
      let identity: SSHPaneLaunchIdentity?
      switch resolution {
      case .resolved(let resolvedIdentity):
        identity = resolvedIdentity
      case .failed:
        return .failed(
          Self.failure(request.id, "SSH profile lookup failed.", "ssh_profile_lookup_failed")
        )
      case .invalidProfileID:
        return .failed(
          Self.failure(request.id, "SSH profile ID is invalid.", "ssh_invalid_profile_id")
        )
      }
      guard let identity else {
        return .unavailable(Self.unavailableProfile())
      }
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id,
            "SSH pane creation must run on the main thread.",
            "ssh_off_main_thread"
          ))
      }
      switch MainActor.assumeIsolated({ createPaneIdentity(identity, context) }) {
      case .succeeded:
        return Self.succeeded(request.id)
      case .created(let paneID):
        return .succeeded(ActionDispatchReceipt(
          actionID: request.id, details: ["pane_id": .string(paneID.rawValue)]))
      case .unavailable(let unavailable):
        return .unavailable(unavailable)
      case .failed(let failure):
        return .failed(failure)
      }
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

private enum SSHProfileResolutionOutcome: Sendable {
  case resolved(SSHPaneLaunchIdentity?)
  case failed
  case invalidProfileID
}
