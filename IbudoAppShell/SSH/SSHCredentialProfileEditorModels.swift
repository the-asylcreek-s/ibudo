import IbudoCore
import Observation

public struct SSHCredentialFieldPresentation: Equatable, Sendable {
  public let status: String?
  public let validationMessage: String?
  public let resultMessage: String?
}

struct SSHCredentialProfileEditorSaveSnapshot {
  let drafts: [SSHCredentialPurpose: String]
  let draftRevisions: [SSHCredentialPurpose: Int]
  let administratorUsesLogin: Bool
  let administratorSharingRevision: Int
}

@MainActor
@Observable
public final class SSHCredentialProfileEditorState {
  public static let fixedProtectionExplanation = "System authentication required when used"

  public var loginPassword = "" {
    didSet { draftChanged(.loginPassword) }
  }
  public var privateKeyPassphrase = "" {
    didSet { draftChanged(.privateKeyPassphrase) }
  }
  public var administratorPassword = "" {
    didSet { draftChanged(.administratorPassword) }
  }
  public var administratorUsesLogin: Bool {
    didSet {
      if administratorUsesLogin, !isConsumingResult { administratorPassword = "" }
      if !isConsumingResult { administratorSharingRevision &+= 1 }
      draftChanged(nil)
    }
  }
  private var presentationRevision = 0

  @ObservationIgnored private var configuredPurposes: Set<SSHCredentialPurpose>
  @ObservationIgnored private var administratorWasShared: Bool
  @ObservationIgnored private var outcomes: [SSHCredentialPurpose: SSHCredentialOutcome] = [:]
  @ObservationIgnored private var draftRevisions: [SSHCredentialPurpose: Int] = [:]
  @ObservationIgnored private var administratorSharingRevision = 0
  @ObservationIgnored private var isConsumingResult = false
  @ObservationIgnored private var change: @MainActor () -> Void = {}

  public init(
    configuredCredentials: [SSHCredentialPurpose: SSHCredentialPresentation] = [:],
    administratorUsesLogin: Bool = false
  ) {
    configuredPurposes = Set(configuredCredentials.keys)
    administratorWasShared = administratorUsesLogin
    self.administratorUsesLogin = administratorUsesLogin
  }

  public var canUseLoginForAdministrator: Bool {
    configuredPurposes.contains(.loginPassword) || !loginPassword.isEmpty
  }

  public var isAdministratorInputDisabled: Bool {
    administratorUsesLogin
  }

  public var isValid: Bool {
    guard Self.validSecret(loginPassword),
      Self.validSecret(privateKeyPassphrase),
      Self.validSecret(administratorPassword)
    else { return false }
    guard !administratorUsesLogin || canUseLoginForAdministrator else { return false }
    return !administratorWasShared || administratorUsesLogin || !administratorPassword.isEmpty
  }

  public func configureChange(_ change: @escaping @MainActor () -> Void) {
    self.change = change
  }

  public func presentation(for purpose: SSHCredentialPurpose) -> SSHCredentialFieldPresentation {
    _ = presentationRevision
    return SSHCredentialFieldPresentation(
      status: configuredPurposes.contains(purpose) ? "Configured" : nil,
      validationMessage: validationMessage(for: purpose),
      resultMessage: outcomes[purpose].map(Self.message(for:)))
  }

  public var accessibilityPresentation: String {
    SSHCredentialPurpose.allCases.map { purpose in
      [
        purpose.fieldLabel, presentation(for: purpose).status,
        presentation(for: purpose).resultMessage,
      ]
      .compactMap { $0 }
      .joined(separator: " ")
    }
    .joined(separator: " ")
  }

  public func coordinationRequest() throws -> SSHCredentialCoordinationRequest {
    try SSHCredentialCoordinationRequest(
      mutations: try SSHCredentialPurpose.allCases.compactMap(mutation(for:)))
  }

  public func consume(_ result: SSHCredentialCoordinationResult) {
    isConsumingResult = true
    defer {
      isConsumingResult = false
      presentationRevision &+= 1
    }
    for purposeOutcome in result.purposeOutcomes {
      outcomes[purposeOutcome.purpose] = purposeOutcome.outcome
      switch purposeOutcome.outcome {
      case .saved:
        configuredPurposes.insert(purposeOutcome.purpose)
        clearDraft(for: purposeOutcome.purpose)
      case .preserved, .cancelled:
        clearDraft(for: purposeOutcome.purpose)
      case .authenticationDenied, .keychainLocked, .itemMissing, .staleProfile,
        .profileSaveFailed, .keychainCleanupFailed, .failed:
        break
      }
    }
  }

  public func rebase(
    configuredPurposes: Set<SSHCredentialPurpose>,
    administratorUsesLogin: Bool
  ) {
    isConsumingResult = true
    self.configuredPurposes = configuredPurposes
    administratorWasShared = administratorUsesLogin
    self.administratorUsesLogin = administratorUsesLogin
    isConsumingResult = false
  }

  func saveSnapshot() -> SSHCredentialProfileEditorSaveSnapshot {
    SSHCredentialProfileEditorSaveSnapshot(
      drafts: Dictionary(
        uniqueKeysWithValues: SSHCredentialPurpose.allCases.map { ($0, secretDraft(for: $0)) }),
      draftRevisions: draftRevisions,
      administratorUsesLogin: administratorUsesLogin,
      administratorSharingRevision: administratorSharingRevision)
  }

  func rebase(
    configuredPurposes: Set<SSHCredentialPurpose>,
    administratorUsesLogin: Bool,
    result: SSHCredentialCoordinationResult,
    submitted: SSHCredentialProfileEditorSaveSnapshot
  ) {
    let current = saveSnapshot()
    let outcomesByPurpose = Dictionary(
      uniqueKeysWithValues: result.purposeOutcomes.map { ($0.purpose, $0.outcome) })
    isConsumingResult = true
    defer {
      isConsumingResult = false
      presentationRevision &+= 1
    }
    self.configuredPurposes = configuredPurposes
    administratorWasShared = administratorUsesLogin
    self.administratorUsesLogin = rebasedAdministratorSharing(
      authoritative: administratorUsesLogin,
      outcome: outcomesByPurpose[.administratorPassword],
      submitted: submitted,
      current: current)
    for purposeOutcome in result.purposeOutcomes {
      outcomes[purposeOutcome.purpose] = purposeOutcome.outcome
      let hasNewerDraft =
        current.draftRevisions[purposeOutcome.purpose]
        != submitted.draftRevisions[purposeOutcome.purpose]
      if Self.clearsSubmittedDraft(purposeOutcome.outcome), !hasNewerDraft {
        clearDraft(for: purposeOutcome.purpose)
      } else {
        setDraft(
          hasNewerDraft
            ? current.drafts[purposeOutcome.purpose] ?? ""
            : submitted.drafts[purposeOutcome.purpose] ?? "",
          for: purposeOutcome.purpose)
      }
    }
  }

  public func clearDrafts() {
    loginPassword = ""
    privateKeyPassphrase = ""
    administratorPassword = ""
  }

  private func mutation(
    for purpose: SSHCredentialPurpose
  ) throws -> SSHCredentialFormMutation? {
    if purpose == .administratorPassword, administratorUsesLogin {
      return try SSHCredentialFormMutation(purpose: purpose, changeIntent: .preserve)
    }
    let value = secretDraft(for: purpose)
    let configured = configuredPurposes.contains(purpose)
    guard !value.isEmpty else {
      return configured
        ? try SSHCredentialFormMutation(purpose: purpose, changeIntent: .preserve)
        : nil
    }
    let secret = try SSHCredentialSecret(validating: value)
    return try SSHCredentialFormMutation(
      purpose: purpose,
      changeIntent: configured ? .replace : .create,
      secret: secret)
  }

  private func validationMessage(for purpose: SSHCredentialPurpose) -> String? {
    if purpose == .administratorPassword,
      administratorWasShared,
      !administratorUsesLogin,
      administratorPassword.isEmpty
    {
      return "Enter a new administrator password to stop using the login password."
    }
    let value = secretDraft(for: purpose)
    guard !value.isEmpty else { return nil }
    do {
      _ = try SSHCredentialSecret(validating: value)
      return nil
    } catch SSHCredentialSecretValidationError.tooLarge {
      return "Use at most \(SSHCredentialSecret.maxUTF8ByteCount) UTF-8 bytes."
    } catch {
      return "Remove line breaks and control characters."
    }
  }

  private func secretDraft(for purpose: SSHCredentialPurpose) -> String {
    switch purpose {
    case .loginPassword: loginPassword
    case .privateKeyPassphrase: privateKeyPassphrase
    case .administratorPassword: administratorPassword
    }
  }

  private func clearDraft(for purpose: SSHCredentialPurpose) {
    setDraft("", for: purpose)
  }

  private func setDraft(_ value: String, for purpose: SSHCredentialPurpose) {
    switch purpose {
    case .loginPassword: loginPassword = value
    case .privateKeyPassphrase: privateKeyPassphrase = value
    case .administratorPassword: administratorPassword = value
    }
  }

  private func draftChanged(_ purpose: SSHCredentialPurpose?) {
    if !isConsumingResult, let purpose {
      draftRevisions[purpose, default: 0] &+= 1
    }
    if !isConsumingResult { outcomes = [:] }
    change()
  }

  private func rebasedAdministratorSharing(
    authoritative: Bool,
    outcome: SSHCredentialOutcome?,
    submitted: SSHCredentialProfileEditorSaveSnapshot,
    current: SSHCredentialProfileEditorSaveSnapshot
  ) -> Bool {
    if current.administratorSharingRevision != submitted.administratorSharingRevision {
      return current.administratorUsesLogin
    }
    guard let outcome, !Self.clearsSubmittedDraft(outcome) else { return authoritative }
    return submitted.administratorUsesLogin
  }

  private static func clearsSubmittedDraft(_ outcome: SSHCredentialOutcome) -> Bool {
    switch outcome {
    case .saved, .preserved, .cancelled:
      true
    case .authenticationDenied, .keychainLocked, .itemMissing, .staleProfile,
      .profileSaveFailed, .keychainCleanupFailed, .failed:
      false
    }
  }

  private static func validSecret(_ value: String) -> Bool {
    value.isEmpty || (try? SSHCredentialSecret(validating: value)) != nil
  }

  private static func message(for outcome: SSHCredentialOutcome) -> String {
    switch outcome {
    case .saved: "Saved"
    case .preserved: "Preserved"
    case .cancelled: "Cancelled"
    case .authenticationDenied: "System authentication denied"
    case .keychainLocked: "Keychain unavailable"
    case .itemMissing: "Saved credential missing"
    case .staleProfile: "Profile changed"
    case .profileSaveFailed: "Profile save failed"
    case .keychainCleanupFailed: "Cleanup could not finish"
    case .failed: "Credential operation failed"
    }
  }
}

extension SSHCredentialPurpose {
  var fieldLabel: String {
    switch self {
    case .loginPassword: "Login password"
    case .privateKeyPassphrase: "Private-key passphrase"
    case .administratorPassword: "Administrator password"
    }
  }

  var deleteActionTitle: String {
    switch self {
    case .loginPassword: "Delete login password"
    case .privateKeyPassphrase: "Delete key passphrase"
    case .administratorPassword: "Delete administrator password"
    }
  }
}
