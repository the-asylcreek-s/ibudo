import Foundation
import IbudoCore

public enum SSHPaneCreationResult: Equatable, Sendable {
  case succeeded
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
  public let profileActions: SSHProfileActionHandlers
  public let secretInsertionActions: SSHSecretInsertionActionHandlers
  public let importOpenSSHConfigAvailability: ActionAvailabilityEvaluator
  public let importOpenSSHConfig:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let openNewPaneModalAvailability: ActionAvailabilityEvaluator
  public let openNewPaneModal:
    @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  public let newPaneAvailability: ActionAvailabilityEvaluator
  public let newPane: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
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
      @escaping @Sendable (UUID) throws -> SSHPaneLaunchIdentity? = { _ in nil },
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
    profileActions: SSHProfileActionHandlers = .unavailable,
    secretInsertionActions: SSHSecretInsertionActionHandlers = .unavailable,
    openPicker: @escaping @MainActor @Sendable () throws -> Void,
    createPane: @escaping @MainActor @Sendable (SSHHostIntent) -> SSHPaneCreationResult,
    createPaneIdentity:
      @escaping @MainActor @Sendable (SSHPaneLaunchIdentity, ActionContextSnapshot) ->
      SSHPaneCreationResult = { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "SSH runtime is not available.", diagnosticCode: "missing_ssh_runtime"))
      }
  ) {
    self.init(
      resolveProfileIdentity: resolveProfileIdentity,
      availability: availability,
      importOpenSSHConfigAvailability: importOpenSSHConfigAvailability,
      importOpenSSHConfig: importOpenSSHConfig,
      retryRemoteHelperAvailability: retryRemoteHelperAvailability,
      retryRemoteHelper: retryRemoteHelper,
      profileActions: profileActions,
      secretInsertionActions: secretInsertionActions,
      openPicker: openPicker,
      createPane: { intent, _ in createPane(intent) },
      createPaneIdentity: createPaneIdentity
    )
  }

  public init(
    resolveProfileIdentity:
      @escaping @Sendable (UUID) throws -> SSHPaneLaunchIdentity? = { _ in nil },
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
    profileActions: SSHProfileActionHandlers = .unavailable,
    secretInsertionActions: SSHSecretInsertionActionHandlers = .unavailable,
    openPicker: @escaping @MainActor @Sendable () throws -> Void,
    createPane:
      @escaping @MainActor @Sendable (SSHHostIntent, ActionContextSnapshot) ->
      SSHPaneCreationResult,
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
    self.profileActions = profileActions
    self.secretInsertionActions = secretInsertionActions
    self.prepareConnectProfile = { request in
      try Task.checkCancellation()
      guard let profileID = Self.profileID(from: request) else {
        return SSHProfileConnectionPreparation(.invalidProfileID)
      }
      let outcome = await Task.detached(priority: .userInitiated) {
        do {
          return SSHProfileResolutionOutcome.resolved(
            try resolveProfileIdentity(profileID)
          )
        } catch {
          return SSHProfileResolutionOutcome.failed
        }
      }.value
      try Task.checkCancellation()
      return SSHProfileConnectionPreparation(outcome)
    }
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
    self.openNewPaneModalAvailability = availability
    self.openNewPaneModal = { request, _ in
      guard Thread.isMainThread else {
        return .failed(
          Self.failure(
            request.id,
            "SSH picker must open on the main thread.",
            "ssh_off_main_thread"
          ))
      }
      do {
        try MainActor.assumeIsolated {
          try openPicker()
        }
        return Self.succeeded(request.id)
      } catch {
        return .failed(Self.failure(request.id, "SSH picker failed.", "ssh_picker_failed"))
      }
    }

    self.newPaneAvailability = availability
    self.newPane = { request, context in
      do {
        let intent = try Self.hostIntent(from: request)
        _ = try SSHArgvBuilder().buildInvocation(for: intent)
        guard Thread.isMainThread else {
          return .failed(
            Self.failure(
              request.id,
              "SSH pane creation must run on the main thread.",
              "ssh_off_main_thread"
            ))
        }
        switch MainActor.assumeIsolated({ createPane(intent, context) }) {
        case .succeeded:
          return Self.succeeded(request.id)
        case .unavailable(let unavailable):
          return .unavailable(unavailable)
        case .failed(let failure):
          return .failed(failure)
        }
      } catch let error as SSHArgvBuilderError {
        return .failed(Self.validationFailure(request.id, error))
      } catch let error as SSHActionPayloadError {
        return .failed(Self.payloadFailure(request.id, error))
      } catch {
        return .failed(Self.failure(request.id, "SSH pane creation failed.", "ssh_pane_failed"))
      }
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
    availability: { _, _ in .unavailable(unavailableRuntime()) },
    openPicker: { throw SSHActionPayloadError.unavailable },
    createPane: { _ in .unavailable(unavailableRuntime()) }
  )

  private static func hostIntent(from request: ActionRequest) throws -> SSHHostIntent {
    guard let host = optionalHost(from: request) else {
      throw SSHActionPayloadError.missingHost
    }

    return SSHHostIntent(
      rawHost: host,
      requestedUser: optionalString("user", from: request),
      requestedPort: try optionalPort(from: request)
    )
  }

  private static func optionalString(_ key: String, from request: ActionRequest) -> String? {
    guard case .string(let value) = request.payload[key] else {
      return nil
    }

    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func optionalHost(from request: ActionRequest) -> String? {
    guard case .string(let value) = request.payload["host"] else {
      return nil
    }
    return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
  }

  private static func optionalPort(from request: ActionRequest) throws -> Int? {
    guard let payload = request.payload["port"] else {
      return nil
    }
    guard
      case .number(let value) = payload,
      value.isFinite,
      let port = Int(exactly: value),
      (1...65_535).contains(port)
    else {
      throw SSHActionPayloadError.invalidPort
    }
    return port
  }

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

  private static func validationFailure(
    _ actionID: ActionID,
    _ error: SSHArgvBuilderError
  ) -> ActionDispatchFailure {
    switch error {
    case .invalidPort:
      failure(actionID, "SSH port is invalid.", "ssh_invalid_port")
    case .emptyHost, .hostHasBoundaryWhitespace, .optionLikeHost:
      failure(actionID, "SSH host is invalid.", "ssh_invalid_host")
    }
  }

  private static func payloadFailure(
    _ actionID: ActionID,
    _ error: SSHActionPayloadError
  ) -> ActionDispatchFailure {
    switch error {
    case .invalidPort:
      failure(actionID, "SSH port is invalid.", "ssh_invalid_port")
    case .missingHost:
      failure(actionID, "SSH host is required.", "ssh_invalid_host")
    case .unavailable:
      failure(actionID, "SSH runtime is not available.", "missing_ssh_runtime")
    }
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

private enum SSHActionPayloadError: Error {
  case missingHost
  case invalidPort
  case unavailable
}
