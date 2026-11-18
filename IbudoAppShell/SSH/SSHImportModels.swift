import Foundation
import IbudoCore
import Observation

public enum SSHImportConfirmationFailureCode: String, Equatable, Sendable {
  case confirmationFailed = "confirmation_failed"
  case unconfirmed = "operation_unconfirmed"
  case outcomeLost = "operation_outcome_lost"
}

public enum SSHImportConfirmationResult: Equatable, Sendable {
  case succeeded(importedCount: Int)
  case cancelled
  case failure(SSHImportConfirmationFailureCode)

  public var importedCount: Int? {
    guard case .succeeded(let importedCount) = self else { return nil }
    return importedCount
  }
}

public typealias SSHImportConfirmation =
  @MainActor @Sendable ([SSHProfile]) async -> SSHImportConfirmationResult

public struct SSHImportCandidateSummary: Equatable, Sendable {
  public let destination: String
  public let supportedOptions: String

  public init(profile: SSHProfile) {
    let user = profile.username.map { "\($0)@" } ?? ""
    let port = profile.port.map { ":\($0)" } ?? ""
    self.destination = String("\(user)\(profile.address)\(port)".prefix(512))

    var parts = ["Authentication: \(Self.authenticationLabel(profile.authenticationMode))"]
    if !profile.identityFileReferences.isEmpty {
      parts.append("Identity files: \(profile.identityFileReferences.count)")
    }
    if let value = profile.supportedOptions.identitiesOnly {
      parts.append("IdentitiesOnly: \(value.rawValue)")
    }
    if let value = profile.supportedOptions.addKeysToAgent {
      parts.append("AddKeysToAgent: \(value.rawValue)")
    }
    if !profile.supportedOptions.setEnv.isEmpty {
      let names = profile.supportedOptions.setEnv.prefix(3).map(\.name).joined(separator: ", ")
      let suffix = profile.supportedOptions.setEnv.count > 3 ? ", …" : ""
      parts.append("SetEnv: \(profile.supportedOptions.setEnv.count) (\(names)\(suffix))")
    }
    if let value = profile.supportedOptions.permitLocalCommand {
      parts.append("PermitLocalCommand: \(value.rawValue)")
    }
    if profile.supportedOptions.localCommand != nil {
      parts.append("LocalCommand: present (executes locally)")
    }
    if profile.supportedOptions.proxyCommand != nil {
      parts.append("ProxyCommand: present (executes locally)")
    }
    if let value = profile.supportedOptions.connectTimeout {
      parts.append("ConnectTimeout: \(value)s")
    }
    if let value = profile.supportedOptions.strictHostKeyChecking {
      parts.append("StrictHostKeyChecking: \(value.rawValue)")
    }
    if profile.supportedOptions.userKnownHostsFile != nil {
      parts.append("UserKnownHostsFile: present")
    }
    if let value = profile.supportedOptions.logLevel {
      parts.append("LogLevel: \(value.rawValue.uppercased())")
    }
    self.supportedOptions = String(parts.joined(separator: " · ").prefix(512))
  }

  private static func authenticationLabel(_ mode: SSHAuthenticationMode) -> String {
    switch mode {
    case .agentOrDefault: "agent or default"
    case .identityFile: "identity file"
    case .interactive: "interactive"
    }
  }
}

@MainActor
@Observable
public final class SSHImportPreviewState {
  public private(set) var preview: SSHImportPreview?
  public private(set) var acceptedProfileIDs: Set<UUID> = []
  public private(set) var warnedProfileIDs: Set<UUID> = []
  public private(set) var acknowledgedExecutableRiskProfileIDs: Set<UUID> = []
  public private(set) var confirmationResult: SSHImportConfirmationResult?
  private var nextConfirmationGeneration: UInt64 = 0
  private var activeConfirmationGeneration: UInt64?

  public init() {}

  public var isPresented: Bool { preview != nil }
  public var isConfirming: Bool { activeConfirmationGeneration != nil }

  /// A preview whose import the server lost track of can only be closed.
  public var canConfirm: Bool {
    !isConfirming && confirmationResult != .failure(.outcomeLost)
  }

  public var acceptedCount: Int {
    preview?.outcomes.count { if case .accepted = $0 { true } else { false } } ?? 0
  }

  public var warnedCount: Int {
    preview?.outcomes.count { if case .warned = $0 { true } else { false } } ?? 0
  }

  public var rejectedCount: Int {
    preview?.outcomes.count { if case .rejected = $0 { true } else { false } } ?? 0
  }

  public var selectedProfiles: [SSHProfile] {
    guard let preview,
      let selection = try? SSHImportSelection(
        acceptedProfileIDs: acceptedProfileIDs,
        warnedProfileIDs: warnedProfileIDs,
        acknowledgedExecutableRiskProfileIDs:
          acknowledgedExecutableRiskProfileIDs.intersection(warnedProfileIDs))
    else {
      return []
    }
    return preview.confirmationProfiles(selection: selection)
  }

  public var selectedCount: Int { selectedProfiles.count }

  public var confirmationFailureMessage: String? {
    guard case .failure(let code) = confirmationResult else { return nil }
    switch code {
    case .confirmationFailed: return "SSH profiles could not be imported."
    case .unconfirmed:
      return
        "The import is unconfirmed. Keep the same selection and retry to check its original result."
    case .outcomeLost:
      return "The import could not be confirmed. Check your SSH profiles before importing again."
    }
  }

  public var rootFailureMessage: String? {
    guard let failure = preview?.rootFailure else { return nil }
    return switch failure {
    case .unreadableRoot: "The selected OpenSSH config could not be read."
    case .invalidRoot: "The selected OpenSSH config is invalid."
    case .resourceLimitExceeded: "The OpenSSH config exceeded the import limits."
    }
  }

  public func present(_ preview: SSHImportPreview) {
    guard !isConfirming else { return }
    self.preview = preview
    acceptedProfileIDs = Set(
      preview.outcomes.compactMap { outcome in
        guard case .accepted(let candidate) = outcome else { return nil }
        return candidate.profile.id
      })
    warnedProfileIDs = []
    acknowledgedExecutableRiskProfileIDs = []
    confirmationResult = nil
  }

  public func presentUnconfirmed(_ preview: SSHImportPreview, selection: SSHImportSelection) {
    guard !isConfirming else { return }
    present(preview)
    acceptedProfileIDs = selection.acceptedProfileIDs
    warnedProfileIDs = selection.warnedProfileIDs
    acknowledgedExecutableRiskProfileIDs = selection.acknowledgedExecutableRiskProfileIDs
    confirmationResult = .failure(.unconfirmed)
  }

  public func setAcceptedSelected(_ profileID: UUID, selected: Bool) {
    guard containsAcceptedProfile(profileID) else { return }
    if selected {
      acceptedProfileIDs.insert(profileID)
    } else {
      acceptedProfileIDs.remove(profileID)
    }
  }

  @discardableResult
  public func setWarnedSelected(_ profileID: UUID, selected: Bool) -> Bool {
    guard containsWarnedProfile(profileID) else { return false }
    if selected {
      guard acknowledgedExecutableRiskProfileIDs.contains(profileID) else { return false }
      warnedProfileIDs.insert(profileID)
    } else {
      warnedProfileIDs.remove(profileID)
    }
    return true
  }

  public func setExecutableRiskAcknowledged(_ profileID: UUID, acknowledged: Bool) {
    guard containsWarnedProfile(profileID) else { return }
    if acknowledged {
      acknowledgedExecutableRiskProfileIDs.insert(profileID)
    } else {
      acknowledgedExecutableRiskProfileIDs.remove(profileID)
      warnedProfileIDs.remove(profileID)
    }
  }

  public func dismiss() {
    preview = nil
    acceptedProfileIDs = []
    warnedProfileIDs = []
    acknowledgedExecutableRiskProfileIDs = []
    activeConfirmationGeneration = nil
    confirmationResult = nil
  }

  public func confirm(
    using confirmation: SSHImportConfirmation
  ) async {
    guard preview != nil, canConfirm else { return }
    let profiles = selectedProfiles
    nextConfirmationGeneration += 1
    let generation = nextConfirmationGeneration
    activeConfirmationGeneration = generation
    confirmationResult = nil
    let result = await confirmation(profiles)
    guard activeConfirmationGeneration == generation else { return }
    activeConfirmationGeneration = nil
    confirmationResult = result
    switch result {
    case .succeeded:
      dismiss()
      confirmationResult = result
    case .cancelled:
      break
    case .failure:
      break
    }
  }

  private func containsAcceptedProfile(_ profileID: UUID) -> Bool {
    preview?.outcomes.contains {
      guard case .accepted(let candidate) = $0 else { return false }
      return candidate.profile.id == profileID
    } == true
  }

  private func containsWarnedProfile(_ profileID: UUID) -> Bool {
    preview?.outcomes.contains {
      guard case .warned(let candidate) = $0 else { return false }
      return candidate.profile.id == profileID
    } == true
  }
}
