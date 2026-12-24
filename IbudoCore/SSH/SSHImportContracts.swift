import Foundation

public enum SSHImportRootFailure: String, Sendable, Codable, Equatable {
  case unreadableRoot = "unreadable_root"
  case invalidRoot = "invalid_root"
  case resourceLimitExceeded = "resource_limit_exceeded"
  /// The server gave no preview, which says nothing about the config file.
  case previewUnavailable = "preview_unavailable"
}

/// A `Host` alias from the owner's `~/.ssh/config`. Importing creates a row whose address is the alias.
public struct SSHImportAlias: Sendable, Codable, Equatable {
  public let alias: String
  public let sourceFile: String
  public let line: Int
  public let alreadyImported: Bool
  /// Settings from the alias's own `Host` blocks, for display only. `Host *` and `Match` blocks are not applied.
  public let hostName: String?
  public let user: String?
  public let port: String?
  public let identityFile: String?
  public let proxyJump: String?

  public init(
    alias: String, sourceFile: String, line: Int, alreadyImported: Bool, hostName: String? = nil,
    user: String? = nil, port: String? = nil, identityFile: String? = nil, proxyJump: String? = nil
  ) {
    self.alias = alias
    self.sourceFile = sourceFile
    self.line = line
    self.alreadyImported = alreadyImported
    self.hostName = hostName
    self.user = user
    self.port = port
    self.identityFile = identityFile
    self.proxyJump = proxyJump
  }
}

public struct SSHImportPreview: Sendable, Codable, Equatable {
  public let aliases: [SSHImportAlias]
  public let rootFailure: SSHImportRootFailure?

  public init(aliases: [SSHImportAlias] = [], rootFailure: SSHImportRootFailure? = nil) {
    self.aliases = aliases
    self.rootFailure = rootFailure
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      aliases: try container.decodeIfPresent([SSHImportAlias].self, forKey: .aliases) ?? [],
      rootFailure: try container.decodeIfPresent(SSHImportRootFailure.self, forKey: .rootFailure))
  }

  public var newAliases: [String] {
    aliases.filter { !$0.alreadyImported }.map(\.alias)
  }
}

public enum SSHImportLimits {
  public static let maxAliases = 1_024
}
