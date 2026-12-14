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
  private static let reservedEnvironmentName = "IBUDO_REMOTE_CWD_CHANNEL"

  public init(executablePath: String = "/usr/bin/ssh") {
    self.executablePath = executablePath
  }

  public func buildInvocation(for identity: SSHPaneLaunchIdentity) throws -> SSHInvocation {
    switch identity {
    case .profile(_, _, let snapshot):
      return try buildProfileInvocation(snapshot)
    }
  }

  private func buildProfileInvocation(_ snapshot: SSHProfileLaunchSnapshot) throws -> SSHInvocation
  {
    try validateHost(snapshot.address)

    var arguments = [
      "-o", "ServerAliveInterval=15",
      "-o", "ServerAliveCountMax=5",
    ]
    if let username = snapshot.username {
      arguments.append(contentsOf: ["-l", username])
    }
    if let port = snapshot.port {
      arguments.append(contentsOf: ["-p", String(port)])
    }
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
    let setEnv = options.setEnv.filter { $0.name != Self.reservedEnvironmentName }
    if !setEnv.isEmpty {
      let assignments = setEnv.map { assignment in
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
    if let proxyCommand = options.proxyCommand {
      arguments.append(contentsOf: ["-o", "ProxyCommand=\(proxyCommand)"])
    }
    if let connectTimeout = options.connectTimeout {
      arguments.append(contentsOf: ["-o", "ConnectTimeout=\(connectTimeout)"])
    }
    if let strictHostKeyChecking = options.strictHostKeyChecking {
      arguments.append(contentsOf: ["-o", "StrictHostKeyChecking=\(strictHostKeyChecking.rawValue)"])
    }
    if let userKnownHostsFile = options.userKnownHostsFile {
      let needsQuotes = userKnownHostsFile.contains {
        $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == "\\"
      }
      let escaped = userKnownHostsFile
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
      let path = needsQuotes ? "\"\(escaped)\"" : userKnownHostsFile
      arguments.append(contentsOf: ["-o", "UserKnownHostsFile=\(path)"])
    }
    if let logLevel = options.logLevel {
      arguments.append(contentsOf: ["-o", "LogLevel=\(logLevel.rawValue)"])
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
}

public enum SSHArgvBuilderError: Error, Sendable, Equatable {
  case emptyHost
  case hostHasBoundaryWhitespace(String)
  case optionLikeHost(String)
}
