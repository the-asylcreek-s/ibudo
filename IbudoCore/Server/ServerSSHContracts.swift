import Foundation

/// Editable values only. Credential ownership and provenance are server-owned.
public struct ServerSSHProfileDraft: Codable, Sendable, Equatable {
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

  public init(_ draft: SSHProfileEditableDraft) {
    displayName = draft.displayName
    address = draft.address
    username = draft.username
    port = draft.port
    identityFilePaths = draft.identityFilePaths
    tags = draft.tags
    isFavorite = draft.isFavorite
    identitiesOnly = draft.identitiesOnly
    addKeysToAgent = draft.addKeysToAgent
    setEnv = draft.setEnv
    permitLocalCommand = draft.permitLocalCommand
    localCommand = draft.localCommand
    proxyCommand = draft.proxyCommand
    connectTimeout = draft.connectTimeout
    strictHostKeyChecking = draft.strictHostKeyChecking
    userKnownHostsFile = draft.userKnownHostsFile
    logLevel = draft.logLevel
  }
}

public enum ServerSSHProfileMutationOutcome: String, Codable, Sendable {
  case succeeded
  case missing
  case stale
  case unavailable
  case localAuthenticationRequired = "local_authentication_required"
}

public struct ServerSSHProfileMutationResult: Decodable, Sendable {
  public let outcome: ServerSSHProfileMutationOutcome
  public let profile: SSHProfile?
}
