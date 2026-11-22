import Foundation

public struct SSHImportCandidateInput: Sendable, Codable, Equatable {
  public let hostSelector: String
  public let hostName: String?
  public let user: String?
  public let port: UInt16?
  public let identityFilePaths: [String]
  public let options: SSHProfileOptions
  public let provenance: SSHProfileSourceProvenance?

  public init(
    hostSelector: String,
    hostName: String? = nil,
    user: String? = nil,
    port: UInt16? = nil,
    identityFilePaths: [String] = [],
    options: SSHProfileOptions = .empty,
    provenance: SSHProfileSourceProvenance? = nil
  ) throws {
    guard !hostSelector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      hostSelector.count <= SSHSourceProvenanceLimits.maxHostSelectorLength,
      !hostSelector.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
      hostName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
      hostName?.count ?? 0 <= SSHProfileLimits.maxAddressLength,
      hostName?.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) != true,
      user?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
      user?.count ?? 0 <= SSHProfileLimits.maxUsernameLength,
      user?.unicodeScalars.contains(where: {
        CharacterSet.whitespacesAndNewlines.contains($0)
          || CharacterSet.controlCharacters.contains($0)
      }) != true,
      port != 0,
      identityFilePaths.count <= SSHProfileLimits.maxIdentityReferences,
      provenance?.hostSelector == nil || provenance?.hostSelector == hostSelector
    else {
      throw SSHImportContractValidationError.invalidCandidate
    }
    do {
      _ = try identityFilePaths.map(SSHIdentityFileReference.init(path:))
    } catch {
      throw SSHImportContractValidationError.invalidCandidate
    }
    self.hostSelector = hostSelector
    self.hostName = hostName
    self.user = user
    self.port = port
    self.identityFilePaths = identityFilePaths
    self.options = options
    self.provenance = provenance
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      hostSelector: container.decode(String.self, forKey: .hostSelector),
      hostName: container.decodeIfPresent(String.self, forKey: .hostName),
      user: container.decodeIfPresent(String.self, forKey: .user),
      port: container.decodeIfPresent(UInt16.self, forKey: .port),
      identityFilePaths: container.decodeIfPresent([String].self, forKey: .identityFilePaths) ?? [],
      options: container.decodeIfPresent(SSHProfileOptions.self, forKey: .options)
        ?? .empty,
      provenance: container.decodeIfPresent(SSHProfileSourceProvenance.self, forKey: .provenance)
    )
  }

  public func makeProfile(id: UUID = UUID(), commitTimestamp: Date) throws -> SSHProfile {
    let references = try identityFilePaths.map(SSHIdentityFileReference.init(path:))
    let authenticationMode: SSHAuthenticationMode
    switch references.count {
    case 0: authenticationMode = .agentOrDefault
    case 1: authenticationMode = .identityFile
    default: authenticationMode = .interactive
    }
    return try SSHProfile(
      id: id,
      displayName: hostSelector,
      address: hostName ?? hostSelector,
      username: user,
      port: port,
      authenticationMode: authenticationMode,
      identityFileReferences: references,
      supportedOptions: options,
      sourceProvenance: provenance,
      createdAt: commitTimestamp,
      updatedAt: commitTimestamp
    )
  }
}

public enum SSHImportReasonCode: String, Sendable, Codable, Equatable, Hashable {
  case emptyHostSelector = "empty_host_selector"
  case invalidAddress = "invalid_address"
  case invalidUser = "invalid_user"
  case invalidPort = "invalid_port"
  case invalidIdentityFile = "invalid_identity_file"
  case invalidSetEnv = "invalid_set_env"
  case unsupportedOption = "unsupported_option"
  case localCommandExecution = "local_command_execution"
  case proxyCommandExecution = "proxy_command_execution"
  case weakenedHostKeyVerification = "weakened_host_key_verification"
  case includeUnavailable = "include_unavailable"
  case resourceLimitExceeded = "resource_limit_exceeded"

  public static func hostKeyWarning(for options: SSHProfileOptions) -> SSHImportReasonCode? {
    if options.strictHostKeyChecking == .no || options.strictHostKeyChecking == .off
      || options.userKnownHostsFile == "/dev/null"
      || options.userKnownHostsFile?.lowercased() == "none"
    {
      return .weakenedHostKeyVerification
    }
    return nil
  }
}

public enum SSHImportRootFailure: String, Sendable, Codable, Equatable {
  case unreadableRoot = "unreadable_root"
  case invalidRoot = "invalid_root"
  case resourceLimitExceeded = "resource_limit_exceeded"
}

public enum SSHImportContractValidationError: String, Error, Sendable, Codable, Equatable {
  case executableProfileMustBeWarned = "executable_profile_must_be_warned"
  case warnedProfileMustEnableLocalCommand = "warned_profile_must_enable_local_command"
  case tooManyReasonCodes = "too_many_reason_codes"
  case tooManyPreviewOutcomes = "too_many_preview_outcomes"
  case invalidCandidate = "invalid_candidate"
  case invalidSelection = "invalid_selection"
  case invalidReasonCodes = "invalid_reason_codes"
  case invalidPreviewState = "invalid_preview_state"
  case duplicateProfileIdentity = "duplicate_profile_identity"
}

public struct SSHImportAcceptedCandidate: Sendable, Codable, Equatable {
  public let profile: SSHProfile
  public let selectedByDefault: Bool

  public init(profile: SSHProfile) throws {
    guard profile.supportedOptions.localCommand == nil, profile.supportedOptions.proxyCommand == nil else {
      throw SSHImportContractValidationError.executableProfileMustBeWarned
    }
    self.profile = profile
    self.selectedByDefault = true
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(profile: container.decode(SSHProfile.self, forKey: .profile))
  }
}

public struct SSHImportWarnedCandidate: Sendable, Codable, Equatable {
  public let profile: SSHProfile
  public let reasonCodes: [SSHImportReasonCode]
  public let selectedByDefault: Bool

  public init(
    profile: SSHProfile,
    reasonCodes: [SSHImportReasonCode],
    selectedByDefault: Bool = false
  ) throws {
    let localCommand = profile.supportedOptions.permitLocalCommand == .yes
      && profile.supportedOptions.localCommand != nil
    let proxyCommand = profile.supportedOptions.proxyCommand != nil
    let weakenedHostKeyVerification = SSHImportReasonCode.hostKeyWarning(for: profile.supportedOptions) != nil
    guard (localCommand || proxyCommand || weakenedHostKeyVerification),
      (localCommand == reasonCodes.contains(.localCommandExecution)),
      (proxyCommand == reasonCodes.contains(.proxyCommandExecution)),
      (weakenedHostKeyVerification == reasonCodes.contains(.weakenedHostKeyVerification)),
      !selectedByDefault
    else {
      throw SSHImportContractValidationError.warnedProfileMustEnableLocalCommand
    }
    guard reasonCodes.count <= SSHImportLimits.maxReasonCodes else {
      throw SSHImportContractValidationError.tooManyReasonCodes
    }
    guard !reasonCodes.isEmpty, Set(reasonCodes).count == reasonCodes.count else {
      throw SSHImportContractValidationError.invalidReasonCodes
    }
    self.profile = profile
    self.reasonCodes = reasonCodes
    self.selectedByDefault = selectedByDefault
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      profile: container.decode(SSHProfile.self, forKey: .profile),
      reasonCodes: container.decode([SSHImportReasonCode].self, forKey: .reasonCodes),
      selectedByDefault: container.decodeIfPresent(Bool.self, forKey: .selectedByDefault) ?? false
    )
  }
}

public struct SSHImportRejection: Sendable, Codable, Equatable {
  public let location: SSHSourceSpan
  public let reasonCodes: [SSHImportReasonCode]

  public init(location: SSHSourceSpan, reasonCodes: [SSHImportReasonCode]) throws {
    guard reasonCodes.count <= SSHImportLimits.maxReasonCodes else {
      throw SSHImportContractValidationError.tooManyReasonCodes
    }
    guard !reasonCodes.isEmpty, Set(reasonCodes).count == reasonCodes.count else {
      throw SSHImportContractValidationError.invalidReasonCodes
    }
    self.location = location
    self.reasonCodes = reasonCodes
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      location: container.decode(SSHSourceSpan.self, forKey: .location),
      reasonCodes: container.decode([SSHImportReasonCode].self, forKey: .reasonCodes)
    )
  }
}

public enum SSHImportOutcome: Sendable, Codable, Equatable {
  case accepted(SSHImportAcceptedCandidate)
  case warned(SSHImportWarnedCandidate)
  case rejected(SSHImportRejection)
}

public struct SSHImportSelection: Sendable, Codable, Equatable {
  public let acceptedProfileIDs: Set<UUID>
  public let warnedProfileIDs: Set<UUID>
  public let acknowledgedExecutableRiskProfileIDs: Set<UUID>
  fileprivate let usesAcceptedDefaults: Bool

  public init(
    acceptedProfileIDs: Set<UUID> = [],
    warnedProfileIDs: Set<UUID> = [],
    acknowledgedExecutableRiskProfileIDs: Set<UUID> = []
  ) throws {
    let allIDs = acceptedProfileIDs.union(warnedProfileIDs)
      .union(acknowledgedExecutableRiskProfileIDs)
    guard allIDs.count <= SSHImportLimits.maxPreviewOutcomes,
      acceptedProfileIDs.isDisjoint(with: warnedProfileIDs),
      acknowledgedExecutableRiskProfileIDs.isSubset(of: warnedProfileIDs)
    else {
      throw SSHImportContractValidationError.invalidSelection
    }
    self.acceptedProfileIDs = acceptedProfileIDs
    self.warnedProfileIDs = warnedProfileIDs
    self.acknowledgedExecutableRiskProfileIDs = acknowledgedExecutableRiskProfileIDs
    self.usesAcceptedDefaults = false
  }

  private init(usesAcceptedDefaults: Bool) {
    self.acceptedProfileIDs = []
    self.warnedProfileIDs = []
    self.acknowledgedExecutableRiskProfileIDs = []
    self.usesAcceptedDefaults = usesAcceptedDefaults
  }

  public static let defaults = SSHImportSelection(usesAcceptedDefaults: true)

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let accepted = try container.decodeIfPresent(Set<UUID>.self, forKey: .acceptedProfileIDs) ?? []
    let warned = try container.decodeIfPresent(Set<UUID>.self, forKey: .warnedProfileIDs) ?? []
    let acknowledged =
      try container.decodeIfPresent(
        Set<UUID>.self, forKey: .acknowledgedExecutableRiskProfileIDs) ?? []
    let usesDefaults =
      try container.decodeIfPresent(Bool.self, forKey: .usesAcceptedDefaults) ?? false
    guard !usesDefaults else {
      guard accepted.isEmpty, warned.isEmpty, acknowledged.isEmpty else {
        throw SSHImportContractValidationError.invalidSelection
      }
      self = .defaults
      return
    }
    try self.init(
      acceptedProfileIDs: accepted,
      warnedProfileIDs: warned,
      acknowledgedExecutableRiskProfileIDs: acknowledged
    )
  }
}

public struct SSHImportPreview: Sendable, Codable, Equatable {
  public let outcomes: [SSHImportOutcome]
  public let rootFailure: SSHImportRootFailure?

  public init(
    outcomes: [SSHImportOutcome] = [], rootFailure: SSHImportRootFailure? = nil
  ) throws {
    guard outcomes.count <= SSHImportLimits.maxPreviewOutcomes else {
      throw SSHImportContractValidationError.tooManyPreviewOutcomes
    }
    guard rootFailure == nil || outcomes.isEmpty else {
      throw SSHImportContractValidationError.invalidPreviewState
    }
    let profileIDs = outcomes.compactMap { outcome -> UUID? in
      switch outcome {
      case .accepted(let candidate): candidate.profile.id
      case .warned(let candidate): candidate.profile.id
      case .rejected: nil
      }
    }
    guard Set(profileIDs).count == profileIDs.count else {
      throw SSHImportContractValidationError.duplicateProfileIdentity
    }
    self.outcomes = outcomes
    self.rootFailure = rootFailure
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      outcomes: container.decodeIfPresent([SSHImportOutcome].self, forKey: .outcomes) ?? [],
      rootFailure: container.decodeIfPresent(SSHImportRootFailure.self, forKey: .rootFailure)
    )
  }

  public func confirmationProfiles(selection: SSHImportSelection) -> [SSHProfile] {
    outcomes.compactMap { outcome in
      switch outcome {
      case .accepted(let candidate):
        guard
          selection.usesAcceptedDefaults
            ? candidate.selectedByDefault
            : selection.acceptedProfileIDs.contains(candidate.profile.id)
        else { return nil }
        return candidate.profile
      case .warned(let candidate):
        guard selection.warnedProfileIDs.contains(candidate.profile.id),
          selection.acknowledgedExecutableRiskProfileIDs.contains(candidate.profile.id)
        else { return nil }
        return candidate.profile
      case .rejected:
        return nil
      }
    }
  }
}

public enum SSHImportLimits {
  public static let maxIncludeDepth = 16
  public static let maxOccurrences = 256
  public static let maxDistinctFiles = 256
  public static let maxBytesPerFile = 8 * 1_024 * 1_024
  public static let maxEvaluatedBytes = 32 * 1_024 * 1_024
  public static let maxReasonCodes = 16
  public static let maxPreviewOutcomes = 256
}
