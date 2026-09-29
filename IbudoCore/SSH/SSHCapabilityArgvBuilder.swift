import Foundation

public enum SSHCapabilityDestinationCommandKind: String, Sendable, Equatable, CaseIterable {
  case probe
  case upload
  case bootstrap
  case cleanup
  case primary
  case filesystem
  case git

  public var role: SSHCapabilityProcessRole {
    switch self {
    case .probe: .probe
    case .upload: .upload
    case .bootstrap: .bootstrap
    case .cleanup: .cleanup
    case .primary: .primary
    case .filesystem: .filesystem
    case .git: .git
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

  public func buildDestinationArgv(
    for launch: ResolvedSSHCapabilityLaunch,
    commandKind: SSHCapabilityDestinationCommandKind
  ) throws -> SSHCapabilityDestinationArgv {
    var arguments: [String]
    switch (launch.launchIdentity, launch.destinationSemantics) {
    case (.profile, .profile(let snapshot)):
      try validateHost(snapshot.address)
      arguments = ["-F", "/dev/null"]
      appendSafetyOptions(to: &arguments)
      if let user = snapshot.username {
        arguments.append(contentsOf: ["-l", user])
      }
      if let port = snapshot.port {
        arguments.append(contentsOf: ["-p", String(port)])
      }
      for identityFile in snapshot.identityFileReferences {
        arguments.append(contentsOf: ["-i", identityFile.path])
      }
      if let identitiesOnly = snapshot.supportedOptions.identitiesOnly {
        arguments.append(contentsOf: ["-o", "IdentitiesOnly=\(identitiesOnly.rawValue)"])
      }
      appendSetEnvironment(snapshot.supportedOptions.setEnv, to: &arguments)
      arguments.append(snapshot.address)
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
      transport == .primary ? .primary : (transport == .git ? .git : .filesystem)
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
}

public enum SSHCapabilityArgvBuilderError: Error, Sendable, Equatable {
  case invalidHost
}
