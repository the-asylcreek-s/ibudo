import Foundation

public enum SSHProfileValidationError: String, Error, Sendable, Codable, Equatable {
  case emptyDisplayName = "empty_display_name"
  case emptyAddress = "empty_address"
  case invalidRevision = "invalid_revision"
  case invalidIdentityFilePath = "invalid_identity_file_path"
  case invalidEnvironmentAssignment = "invalid_environment_assignment"
  case invalidLocalCommandPolicy = "invalid_local_command_policy"
  case invalidTimestampOrder = "invalid_timestamp_order"
  case invalidAuthenticationMode = "invalid_authentication_mode"
  case invalidSupportedOption = "invalid_supported_option"
  case invalidCredentialLink = "invalid_credential_link"
  case invalidUsername = "invalid_username"
  case invalidPort = "invalid_port"
  case invalidSourceIdentity = "invalid_source_identity"
  case invalidSourceSpan = "invalid_source_span"
  case invalidSourceProvenance = "invalid_source_provenance"
  case tooManyContributingSpans = "too_many_contributing_spans"
  case valueTooLong = "value_too_long"
  case tooManyValues = "too_many_values"
  case invalidReasonCodes = "invalid_reason_codes"
  case tooManyFieldReasonCodes = "too_many_field_reason_codes"
}

public enum SSHProfileFieldReasonCode: String, Sendable, Codable, Equatable, Hashable {
  case emptyDisplayName = "empty_display_name"
  case emptyAddress = "empty_address"
  case invalidRevision = "invalid_revision"
  case invalidIdentityFilePath = "invalid_identity_file_path"
  case invalidEnvironmentAssignment = "invalid_environment_assignment"
  case invalidLocalCommandPolicy = "invalid_local_command_policy"
  case invalidTimestampOrder = "invalid_timestamp_order"
  case invalidAuthenticationMode = "invalid_authentication_mode"
  case invalidSupportedOption = "invalid_supported_option"
  case invalidCredentialLink = "invalid_credential_link"
  case invalidUsername = "invalid_username"
  case invalidPort = "invalid_port"
  case invalidSourceIdentity = "invalid_source_identity"
  case invalidSourceSpan = "invalid_source_span"
  case invalidSourceProvenance = "invalid_source_provenance"
  case tooManyContributingSpans = "too_many_contributing_spans"
  case valueTooLong = "value_too_long"
  case tooManyValues = "too_many_values"
}

public enum SSHProfileLimits {
  public static let maxProfileIDUTF8ByteCount = 36
  public static let maxDisplayNameLength = 256
  public static let maxDisplayNameUTF8ByteCount = 4 * maxDisplayNameLength
  public static let maxAddressLength = 1_024
  public static let maxAddressUTF8ByteCount = 4 * maxAddressLength
  public static let maxUsernameLength = 256
  public static let maxUsernameUTF8ByteCount = 4 * maxUsernameLength
  public static let maxIdentityPathLength = 4_096
  public static let maxIdentityPathUTF8ByteCount = 4 * maxIdentityPathLength
  public static let maxEnvironmentNameLength = 256
  public static let maxEnvironmentNameUTF8ByteCount = 4 * maxEnvironmentNameLength
  public static let maxEnvironmentValueLength = 4_096
  public static let maxEnvironmentValueUTF8ByteCount = 4 * maxEnvironmentValueLength
  public static let maxSetEnvEntries = 256
  public static let maxLocalCommandLength = 8_192
  public static let maxLocalCommandUTF8ByteCount = 4 * maxLocalCommandLength
  public static let maxProxyCommandLength = 8_192
  public static let maxProxyCommandUTF8ByteCount = 4 * maxProxyCommandLength
  public static let maxKnownHostsPathLength = 4_096
  public static let maxKnownHostsPathUTF8ByteCount = 4 * maxKnownHostsPathLength
  public static let maxConnectTimeout: UInt32 = 3_600
  public static let maxIdentityReferences = 256
  public static let maxCredentialLinks = 256
  public static let maxCredentialIDUTF8ByteCount = 36
  public static let maxTags = 256
  public static let maxTagLength = 256
  public static let maxTagUTF8ByteCount = 4 * maxTagLength
  public static let maxAuthenticationModeRawUTF8ByteCount = 64
  public static let maxYesNoOptionRawUTF8ByteCount = 64
  public static let maxAddKeysToAgentRawUTF8ByteCount = 64
  public static let maxFieldReasonCodes = 16
}

public struct SSHProfileInvalidResult: Sendable, Codable, Equatable {
  public let profileID: UUID?
  public let reasonCodes: [SSHProfileFieldReasonCode]

  public init(profileID: UUID?, reasonCodes: [SSHProfileFieldReasonCode]) throws {
    guard reasonCodes.count <= SSHProfileLimits.maxFieldReasonCodes else {
      throw SSHProfileValidationError.tooManyFieldReasonCodes
    }
    guard !reasonCodes.isEmpty, Set(reasonCodes).count == reasonCodes.count else {
      throw SSHProfileValidationError.invalidReasonCodes
    }
    self.profileID = profileID
    self.reasonCodes = reasonCodes
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      profileID: container.decodeIfPresent(UUID.self, forKey: .profileID),
      reasonCodes: container.decode([SSHProfileFieldReasonCode].self, forKey: .reasonCodes)
    )
  }
}

public enum SSHProfileReadResult: Sendable, Codable, Equatable {
  case valid(SSHProfile)
  case invalid(SSHProfileInvalidResult)
}

public enum SSHAuthenticationMode: String, Sendable, Codable, Equatable {
  case agentOrDefault = "agent_or_default"
  case identityFile = "identity_file"
  case interactive
}

public enum SSHYesNo: String, Sendable, Codable, Equatable {
  case yes
  case no
}

public enum SSHAddKeysToAgentValue: String, Sendable, Codable, Equatable {
  case yes
  case no
  case ask
  case confirm
}

public enum SSHStrictHostKeyChecking: String, Sendable, Codable, Equatable {
  case yes
  case no
  case ask
  case acceptNew = "accept-new"
  case off
}

public enum SSHLogLevel: String, Sendable, Codable, Equatable {
  case quiet
  case fatal
  case error
  case info
  case verbose
  case debug
  case debug1
  case debug2
  case debug3
}

public struct SSHCredentialID: Sendable, Codable, Equatable, Hashable {
  public let rawValue: UUID

  public init(_ rawValue: UUID) {
    self.rawValue = rawValue
  }
}

public struct SSHProfileCredentialLink: Sendable, Codable, Equatable {
  public let purpose: SSHCredentialPurpose
  public let credentialID: SSHCredentialID

  public init(purpose: SSHCredentialPurpose, credentialID: SSHCredentialID) {
    self.purpose = purpose
    self.credentialID = credentialID
  }

  public static func hasValidSharing(_ links: [Self]) -> Bool {
    Dictionary(grouping: links, by: \.credentialID).values.allSatisfy { shared in
      shared.count == 1
        || (shared.count == 2
          && Set(shared.map(\.purpose)) == [.loginPassword, .administratorPassword])
    }
  }
}

public struct SSHIdentityFileReference: Sendable, Codable, Equatable {
  public let path: String

  public init(path: String) throws {
    guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !path.contains("\0"), path.count <= SSHProfileLimits.maxIdentityPathLength,
      path.utf8.count <= SSHProfileLimits.maxIdentityPathUTF8ByteCount
    else {
      throw SSHProfileValidationError.invalidIdentityFilePath
    }
    self.path = path
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    try self.init(path: container.decode(String.self))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(path)
  }
}

public struct SSHEnvironmentAssignment: Sendable, Codable, Equatable {
  public let name: String
  public let value: String

  public init(name: String, value: String) throws {
    let validStart = name.first?.isLetter == true || name.first == "_"
    let validRemainder = name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    guard validStart, validRemainder,
      name.count <= SSHProfileLimits.maxEnvironmentNameLength,
      name.utf8.count <= SSHProfileLimits.maxEnvironmentNameUTF8ByteCount,
      value.count <= SSHProfileLimits.maxEnvironmentValueLength,
      value.utf8.count <= SSHProfileLimits.maxEnvironmentValueUTF8ByteCount,
      !value.contains("\0")
    else {
      throw SSHProfileValidationError.invalidEnvironmentAssignment
    }
    self.name = name
    self.value = value
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      name: container.decode(String.self, forKey: .name),
      value: container.decode(String.self, forKey: .value)
    )
  }
}

public struct SSHProfileOptions: Sendable, Codable, Equatable {
  public let identitiesOnly: SSHYesNo?
  public let addKeysToAgent: SSHAddKeysToAgentValue?
  public let setEnv: [SSHEnvironmentAssignment]
  public let permitLocalCommand: SSHYesNo?
  public let localCommand: String?
  public let proxyCommand: String?
  public let connectTimeout: UInt32?
  public let strictHostKeyChecking: SSHStrictHostKeyChecking?
  public let userKnownHostsFile: String?
  public let logLevel: SSHLogLevel?

  public static let empty = SSHProfileOptions(unchecked: ())

  private init(unchecked: Void) {
    self.identitiesOnly = nil
    self.addKeysToAgent = nil
    self.setEnv = []
    self.permitLocalCommand = nil
    self.localCommand = nil
    self.proxyCommand = nil
    self.connectTimeout = nil
    self.strictHostKeyChecking = nil
    self.userKnownHostsFile = nil
    self.logLevel = nil
  }

  public init(
    identitiesOnly: SSHYesNo? = nil,
    addKeysToAgent: SSHAddKeysToAgentValue? = nil,
    setEnv: [SSHEnvironmentAssignment] = [],
    permitLocalCommand: SSHYesNo? = nil,
    localCommand: String? = nil,
    proxyCommand: String? = nil,
    connectTimeout: UInt32? = nil,
    strictHostKeyChecking: SSHStrictHostKeyChecking? = nil,
    userKnownHostsFile: String? = nil,
    logLevel: SSHLogLevel? = nil
  ) throws {
    guard localCommand == nil || permitLocalCommand == .yes,
      localCommand?.contains("\0") != true,
      localCommand?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
      localCommand?.count ?? 0 <= SSHProfileLimits.maxLocalCommandLength,
      localCommand?.utf8.count ?? 0 <= SSHProfileLimits.maxLocalCommandUTF8ByteCount
    else {
      throw SSHProfileValidationError.invalidLocalCommandPolicy
    }
    guard connectTimeout.map({ $0 <= SSHProfileLimits.maxConnectTimeout }) ?? true,
      Self.validText(proxyCommand, maxLength: SSHProfileLimits.maxProxyCommandLength, maxBytes: SSHProfileLimits.maxProxyCommandUTF8ByteCount),
      Self.validText(userKnownHostsFile, maxLength: SSHProfileLimits.maxKnownHostsPathLength, maxBytes: SSHProfileLimits.maxKnownHostsPathUTF8ByteCount)
    else { throw SSHProfileValidationError.invalidSupportedOption }
    guard setEnv.count <= SSHProfileLimits.maxSetEnvEntries else {
      throw SSHProfileValidationError.tooManyValues
    }
    self.identitiesOnly = identitiesOnly
    self.addKeysToAgent = addKeysToAgent
    self.setEnv = setEnv
    self.permitLocalCommand = permitLocalCommand
    self.localCommand = localCommand
    self.proxyCommand = proxyCommand
    self.connectTimeout = connectTimeout
    self.strictHostKeyChecking = strictHostKeyChecking
    self.userKnownHostsFile = userKnownHostsFile
    self.logLevel = logLevel
  }

  private static func validText(_ value: String?, maxLength: Int, maxBytes: Int) -> Bool {
    guard let value else { return true }
    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && value.count <= maxLength && value.utf8.count <= maxBytes
      && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      identitiesOnly: container.decodeIfPresent(SSHYesNo.self, forKey: .identitiesOnly),
      addKeysToAgent: container.decodeIfPresent(
        SSHAddKeysToAgentValue.self, forKey: .addKeysToAgent),
      setEnv: container.decodeIfPresent([SSHEnvironmentAssignment].self, forKey: .setEnv) ?? [],
      permitLocalCommand: container.decodeIfPresent(SSHYesNo.self, forKey: .permitLocalCommand),
      localCommand: container.decodeIfPresent(String.self, forKey: .localCommand),
      proxyCommand: container.decodeIfPresent(String.self, forKey: .proxyCommand),
      connectTimeout: container.decodeIfPresent(UInt32.self, forKey: .connectTimeout),
      strictHostKeyChecking: container.decodeIfPresent(SSHStrictHostKeyChecking.self, forKey: .strictHostKeyChecking),
      userKnownHostsFile: container.decodeIfPresent(String.self, forKey: .userKnownHostsFile),
      logLevel: container.decodeIfPresent(SSHLogLevel.self, forKey: .logLevel)
    )
  }
}

public struct SSHSourceSpan: Sendable, Codable, Equatable {
  public let sourceID: String
  public let startLine: UInt
  public let endLine: UInt

  public init(sourceID: String, startLine: UInt, endLine: UInt) throws {
    guard SSHSourceProvenanceLimits.isValidSourceID(sourceID) else {
      throw SSHProfileValidationError.invalidSourceIdentity
    }
    guard startLine > 0, endLine >= startLine,
      endLine <= SSHSourceProvenanceLimits.maxLineNumber
    else {
      throw SSHProfileValidationError.invalidSourceSpan
    }
    self.sourceID = sourceID
    self.startLine = startLine
    self.endLine = endLine
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      sourceID: container.decode(String.self, forKey: .sourceID),
      startLine: container.decode(UInt.self, forKey: .startLine),
      endLine: container.decode(UInt.self, forKey: .endLine)
    )
  }
}

public enum SSHSourceProvenanceLimits {
  public static let maxSourceIDLength = 1_024
  public static let maxSourceIDUTF8ByteCount = 4 * maxSourceIDLength
  public static let maxHostSelectorLength = 1_024
  public static let maxHostSelectorUTF8ByteCount = 4 * maxHostSelectorLength
  public static let maxSourceKindRawUTF8ByteCount = 64
  public static let maxContributingSpans = 256
  public static let maxLineNumber: UInt = 1_000_000_000
  public static let maxImporterVersion: UInt = 1_000_000

  fileprivate static func isValidSourceID(_ sourceID: String) -> Bool {
    !sourceID.isEmpty && sourceID.count <= maxSourceIDLength
      && sourceID.utf8.count <= maxSourceIDUTF8ByteCount
      && sourceID == sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
      && !sourceID.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
  }
}

public enum SSHProfileSourceKind: String, Sendable, Codable, Equatable {
  case openSSHConfig = "openssh_config"
}

public struct SSHProfileSourceProvenance: Sendable, Codable, Equatable {
  public let sourceID: String
  public let hostSelector: String
  public let declaration: SSHSourceSpan
  public let contributingSpans: [SSHSourceSpan]
  public let sourceKind: SSHProfileSourceKind
  public let importerVersion: UInt

  public init(
    sourceID: String,
    hostSelector: String,
    declaration: SSHSourceSpan,
    contributingSpans: [SSHSourceSpan] = [],
    sourceKind: SSHProfileSourceKind = .openSSHConfig,
    importerVersion: UInt
  ) throws {
    guard SSHSourceProvenanceLimits.isValidSourceID(sourceID),
      declaration.sourceID == sourceID,
      !hostSelector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      hostSelector.count <= SSHSourceProvenanceLimits.maxHostSelectorLength,
      hostSelector.utf8.count <= SSHSourceProvenanceLimits.maxHostSelectorUTF8ByteCount,
      !hostSelector.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
      importerVersion > 0, importerVersion <= SSHSourceProvenanceLimits.maxImporterVersion
    else {
      throw SSHProfileValidationError.invalidSourceProvenance
    }
    guard contributingSpans.count <= SSHSourceProvenanceLimits.maxContributingSpans else {
      throw SSHProfileValidationError.tooManyContributingSpans
    }
    self.sourceID = sourceID
    self.hostSelector = hostSelector
    self.declaration = declaration
    self.contributingSpans = contributingSpans
    self.sourceKind = sourceKind
    self.importerVersion = importerVersion
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      sourceID: container.decode(String.self, forKey: .sourceID),
      hostSelector: container.decode(String.self, forKey: .hostSelector),
      declaration: container.decode(SSHSourceSpan.self, forKey: .declaration),
      contributingSpans: container.decodeIfPresent(
        [SSHSourceSpan].self, forKey: .contributingSpans) ?? [],
      sourceKind: container.decodeIfPresent(SSHProfileSourceKind.self, forKey: .sourceKind)
        ?? .openSSHConfig,
      importerVersion: container.decode(UInt.self, forKey: .importerVersion)
    )
  }
}

public struct SSHProfile: Sendable, Codable, Equatable {
  public let id: UUID
  public let profileRevision: UInt64
  public let displayName: String
  public let address: String
  public let username: String?
  public let port: UInt16?
  public let authenticationMode: SSHAuthenticationMode
  public let identityFileReferences: [SSHIdentityFileReference]
  public let supportedOptions: SSHProfileOptions
  public let credentialLinks: [SSHProfileCredentialLink]
  public let tags: [String]
  public let isFavorite: Bool
  public let sourceProvenance: SSHProfileSourceProvenance?
  public let createdAt: Date
  public let updatedAt: Date
  public let lastSuccessfulConnectionAt: Date?
  public let lastLaunchAttemptAt: Date?

  public init(
    id: UUID = UUID(),
    profileRevision: UInt64 = 1,
    displayName: String,
    address: String,
    username: String? = nil,
    port: UInt16? = nil,
    authenticationMode: SSHAuthenticationMode = .agentOrDefault,
    identityFileReferences: [SSHIdentityFileReference] = [],
    supportedOptions: SSHProfileOptions = .empty,
    credentialLinks: [SSHProfileCredentialLink] = [],
    tags: [String] = [],
    isFavorite: Bool = false,
    sourceProvenance: SSHProfileSourceProvenance? = nil,
    createdAt: Date,
    updatedAt: Date,
    lastSuccessfulConnectionAt: Date? = nil,
    lastLaunchAttemptAt: Date? = nil
  ) throws {
    guard profileRevision > 0, profileRevision <= UInt64(Int64.max) else {
      throw SSHProfileValidationError.invalidRevision
    }
    guard !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !displayName.contains("\0"), displayName.count <= SSHProfileLimits.maxDisplayNameLength,
      displayName.utf8.count <= SSHProfileLimits.maxDisplayNameUTF8ByteCount
    else {
      throw SSHProfileValidationError.emptyDisplayName
    }
    guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !address.contains("\0"), address.count <= SSHProfileLimits.maxAddressLength,
      address.utf8.count <= SSHProfileLimits.maxAddressUTF8ByteCount
    else {
      throw SSHProfileValidationError.emptyAddress
    }
    if let username {
      guard !username.isEmpty,
        username.count <= SSHProfileLimits.maxUsernameLength,
        username.utf8.count <= SSHProfileLimits.maxUsernameUTF8ByteCount,
        username == username.trimmingCharacters(in: .whitespacesAndNewlines),
        !username.unicodeScalars.contains(where: {
          CharacterSet.whitespacesAndNewlines.contains($0)
            || CharacterSet.controlCharacters.contains($0)
        })
      else {
        throw SSHProfileValidationError.invalidUsername
      }
    }
    guard port != 0 else { throw SSHProfileValidationError.invalidPort }
    guard identityFileReferences.count <= SSHProfileLimits.maxIdentityReferences,
      credentialLinks.count <= SSHProfileLimits.maxCredentialLinks,
      tags.count <= SSHProfileLimits.maxTags
    else {
      throw SSHProfileValidationError.tooManyValues
    }
    guard Set(credentialLinks.map(\.purpose)).count == credentialLinks.count else {
      throw SSHProfileValidationError.invalidCredentialLink
    }
    guard SSHProfileCredentialLink.hasValidSharing(credentialLinks) else {
      throw SSHProfileValidationError.invalidCredentialLink
    }
    guard
      tags.allSatisfy({
        !$0.isEmpty && $0.count <= SSHProfileLimits.maxTagLength
          && $0.utf8.count <= SSHProfileLimits.maxTagUTF8ByteCount
          && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines)
          && !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      })
    else {
      throw SSHProfileValidationError.valueTooLong
    }
    guard createdAt.timeIntervalSince1970.isFinite,
      updatedAt.timeIntervalSince1970.isFinite,
      lastSuccessfulConnectionAt?.timeIntervalSince1970.isFinite != false,
      lastLaunchAttemptAt?.timeIntervalSince1970.isFinite != false,
      updatedAt >= createdAt
    else { throw SSHProfileValidationError.invalidTimestampOrder }
    self.id = id
    self.profileRevision = profileRevision
    self.displayName = displayName
    self.address = address
    self.username = username
    self.port = port
    self.authenticationMode = authenticationMode
    self.identityFileReferences = identityFileReferences
    self.supportedOptions = supportedOptions
    self.credentialLinks = credentialLinks
    self.tags = tags
    self.isFavorite = isFavorite
    self.sourceProvenance = sourceProvenance
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.lastSuccessfulConnectionAt = lastSuccessfulConnectionAt
    self.lastLaunchAttemptAt = lastLaunchAttemptAt
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(UUID.self, forKey: .id),
      profileRevision: container.decodeIfPresent(UInt64.self, forKey: .profileRevision) ?? 1,
      displayName: container.decode(String.self, forKey: .displayName),
      address: container.decode(String.self, forKey: .address),
      username: container.decodeIfPresent(String.self, forKey: .username),
      port: container.decodeIfPresent(UInt16.self, forKey: .port),
      authenticationMode: container.decode(SSHAuthenticationMode.self, forKey: .authenticationMode),
      identityFileReferences: container.decodeIfPresent(
        [SSHIdentityFileReference].self, forKey: .identityFileReferences) ?? [],
      supportedOptions: container.decodeIfPresent(SSHProfileOptions.self, forKey: .supportedOptions)
        ?? .empty,
      credentialLinks: container.decodeIfPresent(
        [SSHProfileCredentialLink].self, forKey: .credentialLinks) ?? [],
      tags: container.decodeIfPresent([String].self, forKey: .tags) ?? [],
      isFavorite: container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false,
      sourceProvenance: container.decodeIfPresent(
        SSHProfileSourceProvenance.self, forKey: .sourceProvenance),
      createdAt: container.decode(Date.self, forKey: .createdAt),
      updatedAt: container.decode(Date.self, forKey: .updatedAt),
      lastSuccessfulConnectionAt: container.decodeIfPresent(
        Date.self, forKey: .lastSuccessfulConnectionAt),
      lastLaunchAttemptAt: container.decodeIfPresent(Date.self, forKey: .lastLaunchAttemptAt)
    )
  }
}
