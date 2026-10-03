import Foundation

public enum SSHProfileEditingLimits {
  public static let maxEncodedDraftByteCount = 16 * 1_024 * 1_024
  public static let maxEncodedOpaqueTokenByteCount = 1_024
}

public enum SSHProfileEditingContractError: String, Error, Sendable, Codable, Equatable {
  case encodedDraftTooLarge = "encoded_draft_too_large"
  case invalidOpaqueToken = "invalid_opaque_token"
}

public struct SSHProfileEditableDraft: Sendable, Equatable {
  public let displayName: String
  public let address: String
  public let username: String?
  public let port: UInt16?
  public let identityFilePaths: [String]
  public let tags: [String]
  public let isFavorite: Bool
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

  public var authenticationMode: SSHAuthenticationMode {
    switch identityFilePaths.count {
    case 0: .agentOrDefault
    case 1: .identityFile
    default: .interactive
    }
  }

  public var executableLocalCommand: String? {
    permitLocalCommand == .yes ? localCommand : nil
  }

  public var hasExecutableCommand: Bool {
    executableLocalCommand != nil || proxyCommand != nil
  }

  public init(
    displayName: String,
    address: String,
    username: String? = nil,
    port: UInt16? = nil,
    identityFilePaths: [String] = [],
    tags: [String] = [],
    isFavorite: Bool = false,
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
    let identityFileReferences = try identityFilePaths.map(SSHIdentityFileReference.init(path:))
    let supportedOptions = try SSHProfileOptions(
      identitiesOnly: identitiesOnly,
      addKeysToAgent: addKeysToAgent,
      setEnv: setEnv,
      permitLocalCommand: permitLocalCommand,
      localCommand: localCommand,
      proxyCommand: proxyCommand,
      connectTimeout: connectTimeout,
      strictHostKeyChecking: strictHostKeyChecking,
      userKnownHostsFile: userKnownHostsFile,
      logLevel: logLevel
    )
    let validationProfile = try SSHProfile(
      displayName: displayName,
      address: address,
      username: username,
      port: port,
      authenticationMode: Self.authenticationMode(for: identityFileReferences.count),
      identityFileReferences: identityFileReferences,
      supportedOptions: supportedOptions,
      tags: tags,
      isFavorite: isFavorite,
      createdAt: .distantPast,
      updatedAt: .distantPast
    )
    _ = try SSHProfileLaunchSnapshot(profile: validationProfile)

    self.displayName = displayName
    self.address = address
    self.username = username
    self.port = port
    self.identityFilePaths = identityFilePaths
    self.tags = tags
    self.isFavorite = isFavorite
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

  public func makeProfile(
    id: UUID = UUID(),
    profileRevision: UInt64 = 1,
    credentialLinks: [SSHProfileCredentialLink] = [],
    sourceProvenance: SSHProfileSourceProvenance? = nil,
    createdAt: Date,
    updatedAt: Date,
    lastSuccessfulConnectionAt: Date? = nil,
    lastLaunchAttemptAt: Date? = nil
  ) throws -> SSHProfile {
    try SSHProfile(
      id: id,
      profileRevision: profileRevision,
      displayName: displayName,
      address: address,
      username: username,
      port: port,
      authenticationMode: authenticationMode,
      identityFileReferences: identityFilePaths.map(SSHIdentityFileReference.init(path:)),
      supportedOptions: SSHProfileOptions(
        identitiesOnly: identitiesOnly,
        addKeysToAgent: addKeysToAgent,
        setEnv: setEnv,
        permitLocalCommand: permitLocalCommand,
        localCommand: localCommand,
        proxyCommand: proxyCommand,
        connectTimeout: connectTimeout,
        strictHostKeyChecking: strictHostKeyChecking,
        userKnownHostsFile: userKnownHostsFile,
        logLevel: logLevel
      ),
      credentialLinks: credentialLinks,
      tags: tags,
      isFavorite: isFavorite,
      sourceProvenance: sourceProvenance,
      createdAt: createdAt,
      updatedAt: updatedAt,
      lastSuccessfulConnectionAt: lastSuccessfulConnectionAt,
      lastLaunchAttemptAt: lastLaunchAttemptAt
    )
  }

  private static func authenticationMode(for identityCount: Int) -> SSHAuthenticationMode {
    switch identityCount {
    case 0: .agentOrDefault
    case 1: .identityFile
    default: .interactive
    }
  }
}

public struct SSHProfileRecoveryToken: Sendable, Codable, Equatable, Hashable {
  public let encodedValue: String

  public init(encodedValue: String) throws {
    try SSHOpaqueProfileToken.validate(encodedValue)
    self.encodedValue = encodedValue
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    try self.init(encodedValue: container.decode(String.self))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(encodedValue)
  }
}

public struct SSHInvalidProfileDeletionToken: Sendable, Codable, Equatable, Hashable {
  public let encodedValue: String

  public init(encodedValue: String) throws {
    try SSHOpaqueProfileToken.validate(encodedValue)
    self.encodedValue = encodedValue
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    try self.init(encodedValue: container.decode(String.self))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(encodedValue)
  }
}

private enum SSHOpaqueProfileToken {
  static func validate(_ encodedValue: String) throws {
    guard !encodedValue.isEmpty,
      encodedValue.utf8.count <= SSHProfileEditingLimits.maxEncodedOpaqueTokenByteCount,
      let data = Data(base64Encoded: encodedValue),
      !data.isEmpty,
      data.base64EncodedString() == encodedValue
    else {
      throw SSHProfileEditingContractError.invalidOpaqueToken
    }
  }
}

public enum SSHProfileMutationFailureCode: String, Sendable, Codable, Equatable {
  case persistenceUnavailable = "persistence_unavailable"
  case transactionFailed = "transaction_failed"
}

public struct SSHProfileMutationAcknowledgement: Sendable, Equatable {
  public init() {}
}

public enum SSHProfileMutationOutcome<Success>: Sendable, Equatable
where Success: Sendable & Equatable {
  case succeeded(Success)
  case missing
  case stale
  case unavailable
  case failed(SSHProfileMutationFailureCode)
}

public enum SSHProfileEditableField: String, Sendable, Codable, Equatable, Hashable {
  case displayName = "display_name"
  case address
  case username
  case port
  case identityFilePaths = "identity_file_paths"
  case tags
  case isFavorite = "is_favorite"
  case identitiesOnly = "identities_only"
  case addKeysToAgent = "add_keys_to_agent"
  case setEnv = "set_env"
  case permitLocalCommand = "permit_local_command"
  case localCommand = "local_command"
  case proxyCommand = "proxy_command"
  case connectTimeout = "connect_timeout"
  case strictHostKeyChecking = "strict_host_key_checking"
  case userKnownHostsFile = "user_known_hosts_file"
  case logLevel = "log_level"
}

public enum SSHProfileRecoveryFieldDisposition: String, Sendable, Codable, Equatable {
  case invalidValueAvailable = "invalid_value_available"
  case unavailable
}

public struct SSHProfileRecoveryFieldMarker: Sendable, Equatable {
  public let field: SSHProfileEditableField
  public let disposition: SSHProfileRecoveryFieldDisposition
  public let reasonCodes: [SSHProfileFieldReasonCode]

  public init(
    field: SSHProfileEditableField,
    disposition: SSHProfileRecoveryFieldDisposition,
    reasonCodes: [SSHProfileFieldReasonCode]
  ) throws {
    guard reasonCodes.count <= SSHProfileLimits.maxFieldReasonCodes else {
      throw SSHProfileValidationError.tooManyFieldReasonCodes
    }
    guard !reasonCodes.isEmpty, Set(reasonCodes).count == reasonCodes.count else {
      throw SSHProfileValidationError.invalidReasonCodes
    }
    self.field = field
    self.disposition = disposition
    self.reasonCodes = reasonCodes
  }

  fileprivate init(
    unavailable field: SSHProfileEditableField,
    reasonCode: SSHProfileFieldReasonCode
  ) {
    self.field = field
    self.disposition = .unavailable
    self.reasonCodes = [reasonCode]
  }
}

public struct SSHProfileRecoveryEnvironmentValue: Sendable, Equatable {
  public let name: String
  public let value: String

  public init(name: String, value: String) throws {
    guard name.count <= SSHProfileLimits.maxEnvironmentNameLength,
      name.utf8.count <= SSHProfileLimits.maxEnvironmentNameUTF8ByteCount,
      value.count <= SSHProfileLimits.maxEnvironmentValueLength,
      value.utf8.count <= SSHProfileLimits.maxEnvironmentValueUTF8ByteCount,
      !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
      !value.contains("\0")
    else {
      throw SSHProfileValidationError.invalidEnvironmentAssignment
    }
    self.name = name
    self.value = value
  }
}

public struct SSHProfileRecoveryEditorValues: Sendable, Equatable {
  public let displayName: String?
  public let address: String?
  public let username: String?
  public let port: UInt16?
  public let identityFilePaths: [String]?
  public let tags: [String]?
  public let isFavorite: Bool?
  public let identitiesOnly: SSHYesNo?
  public let addKeysToAgent: SSHAddKeysToAgentValue?
  public let setEnv: [SSHProfileRecoveryEnvironmentValue]?
  public let permitLocalCommand: SSHYesNo?
  public let localCommand: String?
  public let proxyCommand: String?
  public let connectTimeout: UInt32?
  public let strictHostKeyChecking: SSHStrictHostKeyChecking?
  public let userKnownHostsFile: String?
  public let logLevel: SSHLogLevel?
  public let fieldMarkers: [SSHProfileRecoveryFieldMarker]

  public init(
    displayName: String?,
    address: String?,
    username: String? = nil,
    port: UInt16? = nil,
    identityFilePaths: [String]? = [],
    tags: [String]? = [],
    isFavorite: Bool? = false,
    identitiesOnly: SSHYesNo? = nil,
    addKeysToAgent: SSHAddKeysToAgentValue? = nil,
    setEnv: [SSHProfileRecoveryEnvironmentValue]? = [],
    permitLocalCommand: SSHYesNo? = nil,
    localCommand: String? = nil,
    proxyCommand: String? = nil,
    connectTimeout: UInt32? = nil,
    strictHostKeyChecking: SSHStrictHostKeyChecking? = nil,
    userKnownHostsFile: String? = nil,
    logLevel: SSHLogLevel? = nil,
    fieldMarkers: [SSHProfileRecoveryFieldMarker] = []
  ) throws {
    guard fieldMarkers.count <= SSHProfileLimits.maxFieldReasonCodes,
      fieldMarkers.flatMap(\.reasonCodes).count <= SSHProfileLimits.maxFieldReasonCodes
    else {
      throw SSHProfileValidationError.tooManyFieldReasonCodes
    }
    guard Set(fieldMarkers.map(\.field)).count == fieldMarkers.count else {
      throw SSHProfileValidationError.invalidReasonCodes
    }

    var markers = fieldMarkers
    self.displayName = Self.safeText(
      Self.retained(displayName, field: .displayName, markers: markers),
      maxLength: SSHProfileLimits.maxDisplayNameLength,
      maxUTF8ByteCount: SSHProfileLimits.maxDisplayNameUTF8ByteCount,
      field: .displayName,
      invalidReason: .emptyDisplayName,
      markers: &markers
    )
    self.address = Self.safeText(
      Self.retained(address, field: .address, markers: markers),
      maxLength: SSHProfileLimits.maxAddressLength,
      maxUTF8ByteCount: SSHProfileLimits.maxAddressUTF8ByteCount,
      field: .address,
      invalidReason: .emptyAddress,
      markers: &markers
    )
    self.username = Self.safeText(
      Self.retained(username, field: .username, markers: markers),
      maxLength: SSHProfileLimits.maxUsernameLength,
      maxUTF8ByteCount: SSHProfileLimits.maxUsernameUTF8ByteCount,
      field: .username,
      invalidReason: .invalidUsername,
      markers: &markers
    )
    self.port = Self.retained(port, field: .port, markers: markers)
    self.identityFilePaths = Self.safeStrings(
      Self.retained(identityFilePaths, field: .identityFilePaths, markers: markers),
      maxCount: SSHProfileLimits.maxIdentityReferences,
      maxLength: SSHProfileLimits.maxIdentityPathLength,
      maxUTF8ByteCount: SSHProfileLimits.maxIdentityPathUTF8ByteCount,
      field: .identityFilePaths,
      invalidReason: .invalidIdentityFilePath,
      markers: &markers
    )
    self.tags = Self.safeStrings(
      Self.retained(tags, field: .tags, markers: markers),
      maxCount: SSHProfileLimits.maxTags,
      maxLength: SSHProfileLimits.maxTagLength,
      maxUTF8ByteCount: SSHProfileLimits.maxTagUTF8ByteCount,
      field: .tags,
      invalidReason: .valueTooLong,
      markers: &markers
    )
    self.isFavorite = Self.retained(isFavorite, field: .isFavorite, markers: markers)
    self.identitiesOnly = Self.retained(
      identitiesOnly,
      field: .identitiesOnly,
      markers: markers
    )
    self.addKeysToAgent = Self.retained(
      addKeysToAgent,
      field: .addKeysToAgent,
      markers: markers
    )
    self.setEnv = Self.safeCollection(
      Self.retained(setEnv, field: .setEnv, markers: markers),
      maxCount: SSHProfileLimits.maxSetEnvEntries,
      field: .setEnv,
      markers: &markers
    )
    self.permitLocalCommand = Self.retained(
      permitLocalCommand,
      field: .permitLocalCommand,
      markers: markers
    )
    self.localCommand = Self.safeText(
      Self.retained(localCommand, field: .localCommand, markers: markers),
      maxLength: SSHProfileLimits.maxLocalCommandLength,
      maxUTF8ByteCount: SSHProfileLimits.maxLocalCommandUTF8ByteCount,
      field: .localCommand,
      invalidReason: .invalidLocalCommandPolicy,
      rejectsControlCharacters: false,
      markers: &markers
    )
    self.proxyCommand = Self.safeText(
      Self.retained(proxyCommand, field: .proxyCommand, markers: markers),
      maxLength: SSHProfileLimits.maxProxyCommandLength,
      maxUTF8ByteCount: SSHProfileLimits.maxProxyCommandUTF8ByteCount,
      field: .proxyCommand,
      invalidReason: .invalidSupportedOption,
      markers: &markers)
    self.connectTimeout = Self.retained(connectTimeout, field: .connectTimeout, markers: markers)
    self.strictHostKeyChecking = Self.retained(strictHostKeyChecking, field: .strictHostKeyChecking, markers: markers)
    self.userKnownHostsFile = Self.safeText(
      Self.retained(userKnownHostsFile, field: .userKnownHostsFile, markers: markers),
      maxLength: SSHProfileLimits.maxKnownHostsPathLength,
      maxUTF8ByteCount: SSHProfileLimits.maxKnownHostsPathUTF8ByteCount,
      field: .userKnownHostsFile,
      invalidReason: .invalidSupportedOption,
      markers: &markers)
    self.logLevel = Self.retained(logLevel, field: .logLevel, markers: markers)
    guard markers.count <= SSHProfileLimits.maxFieldReasonCodes,
      markers.flatMap(\.reasonCodes).count <= SSHProfileLimits.maxFieldReasonCodes
    else {
      throw SSHProfileValidationError.tooManyFieldReasonCodes
    }
    guard Set(markers.map(\.field)).count == markers.count,
      markers.allSatisfy({
        !$0.reasonCodes.isEmpty && Set($0.reasonCodes).count == $0.reasonCodes.count
      })
    else {
      throw SSHProfileValidationError.invalidReasonCodes
    }
    self.fieldMarkers = markers
    guard
      markers.allSatisfy({
        $0.disposition != .invalidValueAvailable || hasAvailableValue(for: $0.field)
      })
    else {
      throw SSHProfileValidationError.invalidReasonCodes
    }
  }

  private static func retained<Value>(
    _ value: Value?,
    field: SSHProfileEditableField,
    markers: [SSHProfileRecoveryFieldMarker]
  ) -> Value? {
    markers.contains { $0.field == field && $0.disposition == .unavailable } ? nil : value
  }

  private func hasAvailableValue(for field: SSHProfileEditableField) -> Bool {
    switch field {
    case .displayName: displayName != nil
    case .address: address != nil
    case .username: username != nil
    case .port: port != nil
    case .identityFilePaths: identityFilePaths != nil
    case .tags: tags != nil
    case .isFavorite: isFavorite != nil
    case .identitiesOnly: identitiesOnly != nil
    case .addKeysToAgent: addKeysToAgent != nil
    case .setEnv: setEnv != nil
    case .permitLocalCommand: permitLocalCommand != nil
    case .localCommand: localCommand != nil
    case .proxyCommand: proxyCommand != nil
    case .connectTimeout: connectTimeout != nil
    case .strictHostKeyChecking: strictHostKeyChecking != nil
    case .userKnownHostsFile: userKnownHostsFile != nil
    case .logLevel: logLevel != nil
    }
  }

  private static func safeText(
    _ value: String?,
    maxLength: Int,
    maxUTF8ByteCount: Int,
    field: SSHProfileEditableField,
    invalidReason: SSHProfileFieldReasonCode,
    rejectsControlCharacters: Bool = true,
    markers: inout [SSHProfileRecoveryFieldMarker]
  ) -> String? {
    guard let value else { return nil }
    guard value.count <= maxLength, value.utf8.count <= maxUTF8ByteCount else {
      markUnavailable(field, reasonCode: .valueTooLong, markers: &markers)
      return nil
    }
    guard !value.contains("\0"),
      !rejectsControlCharacters
        || !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    else {
      markUnavailable(field, reasonCode: invalidReason, markers: &markers)
      return nil
    }
    return value
  }

  private static func safeStrings(
    _ values: [String]?,
    maxCount: Int,
    maxLength: Int,
    maxUTF8ByteCount: Int,
    field: SSHProfileEditableField,
    invalidReason: SSHProfileFieldReasonCode,
    markers: inout [SSHProfileRecoveryFieldMarker]
  ) -> [String]? {
    guard let values else { return nil }
    guard values.count <= maxCount else {
      markUnavailable(field, reasonCode: .tooManyValues, markers: &markers)
      return nil
    }
    guard
      values.allSatisfy({
        $0.count <= maxLength && $0.utf8.count <= maxUTF8ByteCount
      })
    else {
      markUnavailable(field, reasonCode: .valueTooLong, markers: &markers)
      return nil
    }
    guard
      values.allSatisfy({
        !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      })
    else {
      markUnavailable(field, reasonCode: invalidReason, markers: &markers)
      return nil
    }
    return values
  }

  private static func safeCollection<Value>(
    _ values: [Value]?,
    maxCount: Int,
    field: SSHProfileEditableField,
    markers: inout [SSHProfileRecoveryFieldMarker]
  ) -> [Value]? {
    guard let values else { return nil }
    guard values.count <= maxCount else {
      markUnavailable(field, reasonCode: .tooManyValues, markers: &markers)
      return nil
    }
    return values
  }

  private static func markUnavailable(
    _ field: SSHProfileEditableField,
    reasonCode: SSHProfileFieldReasonCode,
    markers: inout [SSHProfileRecoveryFieldMarker]
  ) {
    markers.removeAll { $0.field == field }
    markers.append(SSHProfileRecoveryFieldMarker(unavailable: field, reasonCode: reasonCode))
  }
}

public struct SSHProfileRecoveryEditorIntent: Sendable, Equatable {
  public let profileID: UUID
  public let token: SSHProfileRecoveryToken
  public let values: SSHProfileRecoveryEditorValues
  public let sourceProvenance: SSHProfileSourceProvenance?

  public init(
    profileID: UUID,
    token: SSHProfileRecoveryToken,
    values: SSHProfileRecoveryEditorValues,
    sourceProvenance: SSHProfileSourceProvenance? = nil
  ) {
    self.profileID = profileID
    self.token = token
    self.values = values
    self.sourceProvenance = sourceProvenance
  }
}

public enum SSHProfileRecoveryReadOutcome: Sendable, Equatable {
  case available(SSHProfileRecoveryEditorIntent)
  case unavailable
  case missing
  case failed(SSHProfileMutationFailureCode)
}

public enum SSHCommandConfirmationSnapshotInput: Sendable, Equatable {
  case create(draft: SSHProfileEditableDraft)
  case update(
    expectedRevision: SSHProfileRevision,
    previous: SSHProfileEditableDraft,
    draft: SSHProfileEditableDraft
  )
  case duplicate(expectedSourceRevision: SSHProfileRevision, draft: SSHProfileEditableDraft)
  case recovery(recoveryToken: SSHProfileRecoveryToken, draft: SSHProfileEditableDraft)

  public var requiresAcknowledgement: Bool {
    switch self {
    case .create(let draft),
      .duplicate(_, let draft),
      .recovery(_, let draft):
      draft.hasExecutableCommand
    case .update(_, let previous, let draft):
      (draft.executableLocalCommand.map { $0 != previous.executableLocalCommand } ?? false)
        || (draft.proxyCommand.map { $0 != previous.proxyCommand } ?? false)
    }
  }
}
