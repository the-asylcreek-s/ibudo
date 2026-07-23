public struct SSHInvocation: Sendable, Codable, Equatable {
  public var executable: String
  public var arguments: [String]

  public init(executable: String, arguments: [String]) {
    self.executable = executable
    self.arguments = arguments
  }
}

public struct SSHArgvBuilder: Sendable, Equatable {
  public var executablePath: String

  public init(executablePath: String = "/usr/bin/ssh") {
    self.executablePath = executablePath
  }

  public func buildInvocation(for intent: SSHHostIntent) throws -> SSHInvocation {
    try validateHost(intent.rawHost)
    try validatePort(intent.requestedPort)

    var arguments: [String] = []

    if let requestedUser = intent.requestedUser {
      arguments.append(contentsOf: ["-l", requestedUser])
    }

    if let requestedPort = intent.requestedPort {
      arguments.append(contentsOf: ["-p", String(requestedPort)])
    }

    for option in intent.requestedOptions {
      arguments.append(contentsOf: ["-o", option.argumentValue])
    }

    arguments.append(contentsOf: ["-o", "SendEnv=\(SSHRemoteCWDChannel.environmentName)"])
    arguments.append(intent.rawHost)

    return SSHInvocation(executable: executablePath, arguments: arguments)
  }

  public func buildInvocation(for identity: SSHPaneLaunchIdentity) throws -> SSHInvocation {
    switch identity {
    case .manual(let intent):
      return try buildInvocation(for: intent)
    case .profile(_, _, let snapshot):
      return try buildProfileInvocation(snapshot)
    }
  }

  private func buildProfileInvocation(_ snapshot: SSHProfileLaunchSnapshot) throws -> SSHInvocation
  {
    try validateHost(snapshot.address)

    var arguments = [
      "-F", "/dev/null",
      "-o", "ServerAliveInterval=15",
      "-o", "ServerAliveCountMax=5",
    ]
    if let username = snapshot.username {
      arguments.append(contentsOf: ["-l", username])
    }
    arguments.append(contentsOf: ["-p", String(snapshot.port)])
    for identityFile in snapshot.identityFileReferences {
      arguments.append(contentsOf: ["-i", identityFile.path])
    }
    let hasExplicitLocale = snapshot.supportedOptions.setEnv.contains {
      ["LC_ALL", "LC_CTYPE", "LANG"].contains($0.name)
    }
    if !hasExplicitLocale {
      arguments.append(contentsOf: ["-o", "SendEnv=LC_CTYPE"])
    }
    appendSupportedOptions(snapshot.supportedOptions, to: &arguments)
    arguments.append(contentsOf: ["-o", "SendEnv=\(SSHRemoteCWDChannel.environmentName)"])
    arguments.append(snapshot.address)
    return SSHInvocation(executable: executablePath, arguments: arguments)
  }

  private func appendSupportedOptions(_ options: SSHProfileOptions, to arguments: inout [String]) {
    if let identitiesOnly = options.identitiesOnly {
      arguments.append(contentsOf: ["-o", "IdentitiesOnly=\(identitiesOnly.rawValue)"])
    }
    if let addKeysToAgent = options.addKeysToAgent {
      arguments.append(contentsOf: ["-o", "AddKeysToAgent=\(addKeysToAgent.rawValue)"])
    }
    if !options.setEnv.isEmpty {
      let assignments = options.setEnv.map { assignment in
        let value = "\(assignment.name)=\(assignment.value)"
          .replacingOccurrences(of: "\\", with: "\\\\")
          .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(value)\""
      }
      arguments.append(contentsOf: ["-o", "SetEnv=\(assignments.joined(separator: " "))"])
    }
    if let permitLocalCommand = options.permitLocalCommand {
      arguments.append(contentsOf: ["-o", "PermitLocalCommand=\(permitLocalCommand.rawValue)"])
    }
    if let localCommand = options.localCommand {
      arguments.append(contentsOf: ["-o", "LocalCommand=\(localCommand)"])
    }
  }

  private func validateHost(_ host: String) throws {
    let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)

    guard !trimmedHost.isEmpty else {
      throw SSHArgvBuilderError.emptyHost
    }

    guard trimmedHost == host else {
      throw SSHArgvBuilderError.hostHasBoundaryWhitespace(host)
    }

    guard !trimmedHost.hasPrefix("-") else {
      throw SSHArgvBuilderError.optionLikeHost(host)
    }
  }

  private func validatePort(_ port: Int?) throws {
    guard let port else {
      return
    }

    guard (1...65_535).contains(port) else {
      throw SSHArgvBuilderError.invalidPort(port)
    }
  }
}

public enum SSHArgvBuilderError: Error, Sendable, Equatable {
  case emptyHost
  case hostHasBoundaryWhitespace(String)
  case optionLikeHost(String)
  case invalidPort(Int)
}
