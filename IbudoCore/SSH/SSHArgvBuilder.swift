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

    arguments.append(intent.rawHost)

    return SSHInvocation(executable: executablePath, arguments: arguments)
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
