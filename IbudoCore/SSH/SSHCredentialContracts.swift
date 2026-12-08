import Foundation

public enum SSHCredentialPurpose: String, CaseIterable, Sendable, Codable, Equatable, Hashable {
  case loginPassword = "login_password"
  case privateKeyPassphrase = "private_key_passphrase"
  case administratorPassword = "administrator_password"
}

extension SSHCredentialPurpose {
  /// The only managed connection state in which the owner accepts this secret.
  /// Mirrors TerminalServer `sshProtectedPurposeAllowed` (ssh_protected.go).
  public var managedConnectionState: ServerSSHConnectionSnapshot.State {
    switch self {
    case .loginPassword, .privateKeyPassphrase: .authenticating
    case .administratorPassword: .connected
    }
  }
}

public enum SSHCredentialLimits {
  public static let maxPurposeRawUTF8ByteCount = 64
}

public struct SSHCredentialReference: Sendable, Codable, Equatable {
  public let id: SSHCredentialID
  public let createdAt: Date
  public let updatedAt: Date

  public init(
    id: SSHCredentialID,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.id = id
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

public enum SSHCredentialPresentation: String, CaseIterable, Sendable, Codable, Equatable {
  case configured
}

extension SSHCredentialReference {
  public var presentation: SSHCredentialPresentation {
    .configured
  }
}

public enum SSHCredentialSecretValidationError: String, Error, Sendable, Codable, Equatable {
  case empty
  case tooLarge = "too_large"
  case forbiddenControlCharacter = "forbidden_control_character"
}

public struct SSHCredentialSecret: Sendable, Equatable {
  public static let maxUTF8ByteCount = 4_096

  public let value: String

  public init(validating value: String) throws {
    guard !value.isEmpty else {
      throw SSHCredentialSecretValidationError.empty
    }
    guard value.utf8.count <= Self.maxUTF8ByteCount else {
      throw SSHCredentialSecretValidationError.tooLarge
    }
    guard !value.contains("\0"), !value.contains("\r"), !value.contains("\n") else {
      throw SSHCredentialSecretValidationError.forbiddenControlCharacter
    }
    self.value = value
  }
}

public enum SSHCredentialChangeIntent: String, Sendable, Codable, Equatable {
  case preserve
  case create
  case replace
  case remove
}

public enum SSHCredentialFormMutationError: String, Error, Sendable, Equatable {
  case invalidCombination = "invalid_combination"
}

public struct SSHCredentialFormMutation: Sendable, Equatable {
  public let purpose: SSHCredentialPurpose
  public let changeIntent: SSHCredentialChangeIntent
  public let secret: SSHCredentialSecret?

  public init(
    purpose: SSHCredentialPurpose,
    changeIntent: SSHCredentialChangeIntent,
    secret: SSHCredentialSecret? = nil
  ) throws {
    switch (changeIntent, secret != nil) {
    case (.preserve, false),
      (.create, true),
      (.replace, true),
      (.remove, false):
      break
    default:
      throw SSHCredentialFormMutationError.invalidCombination
    }
    self.purpose = purpose
    self.changeIntent = changeIntent
    self.secret = secret
  }
}

public enum SSHCredentialCoordinationRequestError: String, Error, Sendable, Equatable {
  case tooManyPurposes = "too_many_purposes"
  case duplicatePurpose = "duplicate_purpose"
}

public struct SSHCredentialCoordinationRequest: Sendable, Equatable {
  public let mutations: [SSHCredentialFormMutation]

  public init(mutations: [SSHCredentialFormMutation]) throws {
    guard mutations.count <= SSHCredentialPurpose.allCases.count else {
      throw SSHCredentialCoordinationRequestError.tooManyPurposes
    }
    guard Set(mutations.map(\.purpose)).count == mutations.count else {
      throw SSHCredentialCoordinationRequestError.duplicatePurpose
    }
    self.mutations = mutations
  }
}

public enum SSHCredentialDeletionCleanupWorkError: String, Error, Sendable, Codable, Equatable {
  case tooManyCredentialIDs = "too_many_credential_ids"
  case duplicateCredentialID = "duplicate_credential_id"
}

public struct SSHCredentialDeletionCleanupWork: Sendable, Codable, Equatable {
  public let credentialIDs: [SSHCredentialID]

  public init(credentialIDs: [SSHCredentialID]) throws {
    guard credentialIDs.count <= SSHCredentialPurpose.allCases.count else {
      throw SSHCredentialDeletionCleanupWorkError.tooManyCredentialIDs
    }
    guard Set(credentialIDs).count == credentialIDs.count else {
      throw SSHCredentialDeletionCleanupWorkError.duplicateCredentialID
    }
    self.credentialIDs = credentialIDs
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(credentialIDs: container.decode([SSHCredentialID].self, forKey: .credentialIDs))
  }
}

public enum SSHCredentialOutcome: String, CaseIterable, Sendable, Codable, Equatable {
  case saved
  case preserved
  case cancelled
  case authenticationDenied = "authentication_denied"
  case keychainLocked = "keychain_locked"
  case itemMissing = "item_missing"
  case staleProfile = "stale_profile"
  case profileSaveFailed = "profile_save_failed"
  case keychainCleanupFailed = "keychain_cleanup_failed"
  case failed
}

public struct SSHCredentialPurposeOutcome: Sendable, Codable, Equatable {
  public let purpose: SSHCredentialPurpose
  public let outcome: SSHCredentialOutcome

  public init(purpose: SSHCredentialPurpose, outcome: SSHCredentialOutcome) {
    self.purpose = purpose
    self.outcome = outcome
  }
}

public enum SSHCredentialCoordinationResultError: String, Error, Sendable, Equatable {
  case tooManyPurposes = "too_many_purposes"
  case duplicateTouchedPurpose = "duplicate_touched_purpose"
  case duplicatePurposeOutcome = "duplicate_purpose_outcome"
  case missingPurposeOutcome = "missing_purpose_outcome"
  case outcomeForUntouchedPurpose = "outcome_for_untouched_purpose"
}

public struct SSHCredentialCoordinationResult: Sendable, Equatable {
  public let outcome: SSHCredentialOutcome
  public let profileLinksCommitted: Bool
  public let cleanupOutcome: SSHCredentialOutcome?
  public let touchedPurposes: [SSHCredentialPurpose]
  public let purposeOutcomes: [SSHCredentialPurposeOutcome]

  public init(
    outcome: SSHCredentialOutcome,
    profileLinksCommitted: Bool,
    cleanupOutcome: SSHCredentialOutcome? = nil,
    touchedPurposes: [SSHCredentialPurpose],
    purposeOutcomes: [SSHCredentialPurposeOutcome]
  ) throws {
    guard touchedPurposes.count <= SSHCredentialPurpose.allCases.count else {
      throw SSHCredentialCoordinationResultError.tooManyPurposes
    }
    let touchedPurposeSet = Set(touchedPurposes)
    guard touchedPurposeSet.count == touchedPurposes.count else {
      throw SSHCredentialCoordinationResultError.duplicateTouchedPurpose
    }
    let outcomePurposes = purposeOutcomes.map(\.purpose)
    guard Set(outcomePurposes).count == outcomePurposes.count else {
      throw SSHCredentialCoordinationResultError.duplicatePurposeOutcome
    }
    guard outcomePurposes.allSatisfy(touchedPurposeSet.contains) else {
      throw SSHCredentialCoordinationResultError.outcomeForUntouchedPurpose
    }
    guard Set(outcomePurposes) == touchedPurposeSet else {
      throw SSHCredentialCoordinationResultError.missingPurposeOutcome
    }
    self.outcome = outcome
    self.profileLinksCommitted = profileLinksCommitted
    self.cleanupOutcome = cleanupOutcome
    self.touchedPurposes = touchedPurposes
    self.purposeOutcomes = purposeOutcomes
  }
}
