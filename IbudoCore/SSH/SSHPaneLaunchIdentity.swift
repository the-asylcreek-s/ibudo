import Foundation

public struct SSHProfileLaunchSnapshot: Sendable, Codable, Equatable {
  // Older saved sessions predate captured display names.
  public let displayName: String?
  public let address: String
  public let username: String?
  public let port: UInt16?
  public let authenticationMode: SSHAuthenticationMode
  public let identityFileReferences: [SSHIdentityFileReference]
  public let supportedOptions: SSHProfileOptions

  public init(profile: SSHProfile) throws {
    try self.init(
      displayName: profile.displayName,
      address: profile.address,
      username: profile.username,
      port: profile.port,
      authenticationMode: profile.authenticationMode,
      identityFileReferences: profile.identityFileReferences,
      supportedOptions: profile.supportedOptions
    )
  }

  private init(
    displayName: String?,
    address: String,
    username: String?,
    port: UInt16?,
    authenticationMode: SSHAuthenticationMode,
    identityFileReferences: [SSHIdentityFileReference],
    supportedOptions: SSHProfileOptions
  ) throws {
    guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !address.contains("\0"), address.count <= SSHProfileLimits.maxAddressLength
    else {
      throw SSHProfileValidationError.emptyAddress
    }
    if let username {
      guard !username.isEmpty,
        username.count <= SSHProfileLimits.maxUsernameLength,
        username == username.trimmingCharacters(in: .whitespacesAndNewlines),
        !username.unicodeScalars.contains(where: {
          CharacterSet.whitespacesAndNewlines.contains($0)
            || CharacterSet.controlCharacters.contains($0)
        })
      else {
        throw SSHProfileValidationError.invalidUsername
      }
    }
    guard port != 0 else {
      throw SSHProfileValidationError.invalidPort
    }
    guard identityFileReferences.count <= SSHProfileLimits.maxIdentityReferences else {
      throw SSHProfileValidationError.tooManyValues
    }
    guard address == address.trimmingCharacters(in: .whitespacesAndNewlines) else {
      throw SSHProfileLaunchSnapshotError.addressHasBoundaryWhitespace(address)
    }
    guard !address.hasPrefix("-") else {
      throw SSHProfileLaunchSnapshotError.optionLikeAddress(address)
    }

    if let displayName {
      guard !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !displayName.contains("\0"), displayName.count <= SSHProfileLimits.maxDisplayNameLength,
        displayName.utf8.count <= SSHProfileLimits.maxDisplayNameUTF8ByteCount
      else { throw SSHProfileValidationError.emptyDisplayName }
    }
    self.displayName = displayName
    self.address = address
    self.username = username
    self.port = port
    self.authenticationMode = authenticationMode
    self.identityFileReferences = identityFileReferences
    self.supportedOptions = supportedOptions
  }

  // Presentation metadata must not change connection matching or reconnect eligibility.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.address == rhs.address && lhs.username == rhs.username && lhs.port == rhs.port
      && lhs.authenticationMode == rhs.authenticationMode
      && lhs.identityFileReferences == rhs.identityFileReferences
      && lhs.supportedOptions == rhs.supportedOptions
  }

  private enum CodingKeys: String, CodingKey {
    case displayName
    case address
    case username
    case port
    case authenticationMode
    case identityFileReferences
    case supportedOptions
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      displayName: container.decodeIfPresent(String.self, forKey: .displayName),
      address: container.decode(String.self, forKey: .address),
      username: container.decodeIfPresent(String.self, forKey: .username),
      port: container.decodeIfPresent(UInt16.self, forKey: .port),
      authenticationMode: container.decode(SSHAuthenticationMode.self, forKey: .authenticationMode),
      identityFileReferences: container.decode(
        [SSHIdentityFileReference].self,
        forKey: .identityFileReferences
      ),
      supportedOptions: container.decode(SSHProfileOptions.self, forKey: .supportedOptions)
    )
  }
}

public enum SSHProfileLaunchSnapshotError: Error, Sendable, Equatable {
  case addressHasBoundaryWhitespace(String)
  case optionLikeAddress(String)
}

public struct SSHProfileRevision: Sendable, Codable, Equatable, Hashable {
  public let rawValue: UInt64

  public init(_ rawValue: UInt64) throws {
    guard rawValue > 0, rawValue <= UInt64(Int64.max) else {
      throw SSHProfileValidationError.invalidRevision
    }
    self.rawValue = rawValue
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    try self.init(container.decode(UInt64.self))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

public enum SSHPaneLaunchIdentity: Sendable, Codable, Equatable {
  case profile(
    profileID: UUID,
    profileRevision: SSHProfileRevision,
    snapshot: SSHProfileLaunchSnapshot
  )

  public init(profile: SSHProfile) throws {
    self = .profile(
      profileID: profile.id,
      profileRevision: try SSHProfileRevision(profile.profileRevision),
      snapshot: try SSHProfileLaunchSnapshot(profile: profile)
    )
  }

  public var displayLabel: String {
    switch self {
    case .profile(_, _, let snapshot):
      snapshot.displayName ?? "SSH"
    }
  }

  public var address: String {
    switch self {
    case .profile(_, _, let snapshot): snapshot.address
    }
  }

  private enum Kind: String, Codable {
    case profile
  }

  private enum CodingKeys: String, CodingKey {
    case kind
    case profileID
    case profileRevision
    case snapshot
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(Kind.self, forKey: .kind) {
    case .profile:
      self = .profile(
        profileID: try container.decode(UUID.self, forKey: .profileID),
        profileRevision: try container.decode(
          SSHProfileRevision.self,
          forKey: .profileRevision
        ),
        snapshot: try container.decode(SSHProfileLaunchSnapshot.self, forKey: .snapshot)
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .profile(let profileID, let profileRevision, let snapshot):
      try container.encode(Kind.profile, forKey: .kind)
      try container.encode(profileID, forKey: .profileID)
      try container.encode(profileRevision, forKey: .profileRevision)
      try container.encode(snapshot, forKey: .snapshot)
    }
  }
}
