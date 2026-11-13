import Foundation

/// Recovery has optional unavailable fields; it cannot be decoded as an editable draft.
public struct ServerSSHRecoveryValues: Codable, Sendable {
  public let displayName: String?
  public let address: String?
  public let username: String?
  public let port: UInt16?
  public let identityFilePaths: [String]?
  public let tags: [String]?
  public let isFavorite: Bool?
  public let identitiesOnly: SSHYesNo?
  public let addKeysToAgent: SSHAddKeysToAgentValue?
  public let setEnv: [Environment]?
  public let permitLocalCommand: SSHYesNo?
  public let localCommand: String?
  public let proxyCommand: String?
  public let connectTimeout: UInt32?
  public let strictHostKeyChecking: SSHStrictHostKeyChecking?
  public let userKnownHostsFile: String?
  public let logLevel: SSHLogLevel?
  public let fieldMarkers: [Marker]

  public struct Environment: Codable, Sendable {
    public let name: String
    public let value: String
  }

  public struct Marker: Codable, Sendable {
    public let field: SSHProfileEditableField
    public let disposition: SSHProfileRecoveryFieldDisposition
    public let reasonCodes: [SSHProfileFieldReasonCode]
  }

  public init(_ values: SSHProfileRecoveryEditorValues) {
    displayName = values.displayName
    address = values.address
    username = values.username
    port = values.port
    identityFilePaths = values.identityFilePaths
    tags = values.tags
    isFavorite = values.isFavorite
    identitiesOnly = values.identitiesOnly
    addKeysToAgent = values.addKeysToAgent
    setEnv = values.setEnv?.map { Environment(name: $0.name, value: $0.value) }
    permitLocalCommand = values.permitLocalCommand
    localCommand = values.localCommand
    proxyCommand = values.proxyCommand
    connectTimeout = values.connectTimeout
    strictHostKeyChecking = values.strictHostKeyChecking
    userKnownHostsFile = values.userKnownHostsFile
    logLevel = values.logLevel
    fieldMarkers = values.fieldMarkers.map {
      Marker(field: $0.field, disposition: $0.disposition, reasonCodes: $0.reasonCodes)
    }
  }

  public func validatedValues() throws -> SSHProfileRecoveryEditorValues {
    try SSHProfileRecoveryEditorValues(
      displayName: displayName, address: address, username: username, port: port,
      identityFilePaths: identityFilePaths, tags: tags, isFavorite: isFavorite,
      identitiesOnly: identitiesOnly, addKeysToAgent: addKeysToAgent,
      setEnv: setEnv?.map {
        try SSHProfileRecoveryEnvironmentValue(name: $0.name, value: $0.value)
      },
      permitLocalCommand: permitLocalCommand, localCommand: localCommand,
      proxyCommand: proxyCommand, connectTimeout: connectTimeout,
      strictHostKeyChecking: strictHostKeyChecking, userKnownHostsFile: userKnownHostsFile,
      logLevel: logLevel,
      fieldMarkers: fieldMarkers.map {
        try SSHProfileRecoveryFieldMarker(
          field: $0.field, disposition: $0.disposition, reasonCodes: $0.reasonCodes)
      })
  }
}
