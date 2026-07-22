import Foundation

public enum SSHCapabilityDestinationCommandKind: String, Sendable, Equatable, CaseIterable {
  case probe
  case upload
  case bootstrap
  case cleanup
  case primary
  case filesystem

  public var role: SSHCapabilityProcessRole {
    switch self {
    case .probe: .probe
    case .upload: .upload
    case .bootstrap: .bootstrap
    case .cleanup: .cleanup
    case .primary: .primary
    case .filesystem: .filesystem
    }
  }
}

public struct SSHCapabilityDestinationArgv: Sendable, Equatable {
  public let arguments: [String]
  public let commandKind: SSHCapabilityDestinationCommandKind

  fileprivate init(
    arguments: [String],
    commandKind: SSHCapabilityDestinationCommandKind
  ) {
    self.arguments = arguments
    self.commandKind = commandKind
  }
}

public struct SSHCapabilityArgvBuilder: Sendable, Equatable {
  public static let safetyOptions = [
    "BatchMode=yes", "RequestTTY=no", "ControlMaster=no", "ControlPath=none",
    "ControlPersist=no", "ProxyJump=none", "ProxyCommand=none", "ForwardAgent=no",
    "ForwardX11=no", "ClearAllForwardings=yes", "Tunnel=no", "PermitLocalCommand=no",
    "RemoteCommand=none", "AddKeysToAgent=no",
  ]

  public var executablePath: String

  public init(executablePath: String = "/usr/bin/ssh") {
    self.executablePath = executablePath
  }

  public func buildEvaluationInvocation(for launch: ResolvedSSHCapabilityLaunch) throws
    -> SSHInvocation
  {
    guard case .manual(let intent) = launch.launchIdentity,
      case .manual(let manualConfigFilePath) = launch.destinationSemantics
    else {
      throw SSHCapabilityArgvBuilderError.invalidEvaluationRole
    }
    try validateHost(intent.rawHost)
    try validatePath(manualConfigFilePath)
    try validatePort(intent.requestedPort)
    var arguments = ["-F", manualConfigFilePath, "-G"]
    appendIdentityArguments(intent, to: &arguments)
    arguments.append(intent.rawHost)
    return SSHInvocation(
      executable: executablePath,
      arguments: arguments
    )
  }

  public func buildDestinationArgv(
    for launch: ResolvedSSHCapabilityLaunch,
    commandKind: SSHCapabilityDestinationCommandKind
  ) throws -> SSHCapabilityDestinationArgv {
    var arguments: [String]
    switch (launch.launchIdentity, launch.destinationSemantics) {
    case (.manual(let intent), .manual(let manualConfigFilePath)):
      try validatePath(manualConfigFilePath)
      try validateHost(intent.rawHost)
      try validatePort(intent.requestedPort)
      arguments = ["-F", manualConfigFilePath]
      appendSafetyOptions(to: &arguments)
      appendIdentityArguments(intent, to: &arguments)
      arguments.append(intent.rawHost)
    case (.profile, .profile(let snapshot)):
      try validateHost(snapshot.address)
      arguments = ["-F", "/dev/null"]
      appendSafetyOptions(to: &arguments)
      if let user = snapshot.username {
        arguments.append(contentsOf: ["-l", user])
      }
      arguments.append(contentsOf: ["-p", String(snapshot.port)])
      for identityFile in snapshot.identityFileReferences {
        arguments.append(contentsOf: ["-i", identityFile.path])
      }
      if let identitiesOnly = snapshot.supportedOptions.identitiesOnly {
        arguments.append(contentsOf: ["-o", "IdentitiesOnly=\(identitiesOnly.rawValue)"])
      }
      appendSetEnvironment(snapshot.supportedOptions.setEnv, to: &arguments)
      arguments.append(snapshot.address)
    default:
      throw SSHCapabilityArgvBuilderError.invalidResolvedLaunch
    }
    return SSHCapabilityDestinationArgv(
      arguments: arguments,
      commandKind: commandKind
    )
  }

  public func buildHelperInvocation(
    for launch: ResolvedSSHCapabilityLaunch,
    transport: RemoteCapabilityTransport
  ) throws -> SSHInvocation {
    let commandKind: SSHCapabilityDestinationCommandKind =
      transport == .primary ? .primary : .filesystem
    let destination = try buildDestinationArgv(for: launch, commandKind: commandKind)
    let remoteCommand = [
      "ibudo-remote", "serve", "--stdio", "--transport", transport.rawValue,
    ]
    return SSHInvocation(
      executable: executablePath,
      arguments: destination.arguments + remoteCommand
    )
  }

  private func appendSafetyOptions(to arguments: inout [String]) {
    for option in Self.safetyOptions {
      arguments.append(contentsOf: ["-o", option])
    }
  }

  private func appendIdentityArguments(_ intent: SSHHostIntent, to arguments: inout [String]) {
    if let user = intent.requestedUser {
      arguments.append(contentsOf: ["-l", user])
    }
    if let port = intent.requestedPort {
      arguments.append(contentsOf: ["-p", String(port)])
    }
    for option in intent.requestedOptions {
      arguments.append(contentsOf: ["-o", option.argumentValue])
    }
  }

  private func appendSetEnvironment(
    _ assignments: [SSHEnvironmentAssignment],
    to arguments: inout [String]
  ) {
    guard !assignments.isEmpty else { return }
    let values = assignments.map { assignment in
      let value = "\(assignment.name)=\(assignment.value)"
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
      return "\"\(value)\""
    }
    arguments.append(contentsOf: ["-o", "SetEnv=\(values.joined(separator: " "))"])
  }

  private func validateHost(_ host: String) throws {
    guard !host.isEmpty, host == host.trimmingCharacters(in: .whitespacesAndNewlines),
      !host.hasPrefix("-"), !host.contains("\0")
    else {
      throw SSHCapabilityArgvBuilderError.invalidHost
    }
  }

  private func validatePort(_ port: Int?) throws {
    guard port.map({ (1...65_535).contains($0) }) ?? true else {
      throw SSHCapabilityArgvBuilderError.invalidPort
    }
  }

  private func validatePath(_ path: String) throws {
    guard path.hasPrefix("/"), !path.contains("\0"), !path.contains("\n") else {
      throw SSHCapabilityArgvBuilderError.invalidConfigPath
    }
  }
}

public enum SSHCapabilityArgvBuilderError: Error, Sendable, Equatable {
  case invalidHost
  case invalidPort
  case invalidConfigPath
  case invalidEvaluationRole
  case invalidResolvedLaunch
}
