import IbudoCore

public enum SSHSecretInsertionActionID {
  public static let loginPassword: ActionID = "ssh_profile.insert_login_password"
  public static let privateKeyPassphrase: ActionID = "ssh_profile.insert_key_passphrase"
  public static let administratorPassword: ActionID =
    "ssh_profile.insert_administrator_password"

  public static let all: Set<ActionID> = [
    loginPassword,
    privateKeyPassphrase,
    administratorPassword,
  ]

  public static func contains(_ actionID: ActionID) -> Bool {
    all.contains(actionID)
  }
}

public struct SSHSecretInsertionActionHandlers: Sendable {
  public typealias Availability =
    @Sendable (SSHCredentialPurpose, ActionRequest, ActionContextSnapshot) -> ActionAvailability
  public typealias Execution =
    @MainActor @Sendable (
      SSHCredentialPurpose,
      ActionRequest,
      ActionContextSnapshot,
      ActionDispatchConfirmation,
      ActionDispatchExecutor
    ) async throws -> ActionDispatchResult

  public let loginPasswordAvailability: ActionAvailabilityEvaluator
  public let insertLoginPassword: AsyncActionHandler
  public let keyPassphraseAvailability: ActionAvailabilityEvaluator
  public let insertKeyPassphrase: AsyncActionHandler
  public let administratorPasswordAvailability: ActionAvailabilityEvaluator
  public let insertAdministratorPassword: AsyncActionHandler

  public init(
    availability: @escaping Availability,
    execute: @escaping Execution
  ) {
    loginPasswordAvailability = { request, context in
      availability(.loginPassword, request, context)
    }
    insertLoginPassword = { request, context, confirmation, executor in
      try await execute(.loginPassword, request, context, confirmation, executor)
    }
    keyPassphraseAvailability = { request, context in
      availability(.privateKeyPassphrase, request, context)
    }
    insertKeyPassphrase = { request, context, confirmation, executor in
      try await execute(.privateKeyPassphrase, request, context, confirmation, executor)
    }
    administratorPasswordAvailability = { request, context in
      availability(.administratorPassword, request, context)
    }
    insertAdministratorPassword = { request, context, confirmation, executor in
      try await execute(.administratorPassword, request, context, confirmation, executor)
    }
  }

  public static let unavailable = SSHSecretInsertionActionHandlers(
    availability: { _, _, _ in .unavailable(unavailableReason) },
    execute: { _, _, _, _, _ in .unavailable(unavailableReason) }
  )

  private static let unavailableReason = ActionUnavailable(
    reason: "SSH secret insertion is not available.",
    diagnosticCode: "missing_ssh_secret_insertion"
  )
}
