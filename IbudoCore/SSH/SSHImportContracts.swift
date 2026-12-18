import Foundation

public enum SSHImportRootFailure: String, Sendable, Codable, Equatable {
  case unreadableRoot = "unreadable_root"
  case invalidRoot = "invalid_root"
  case resourceLimitExceeded = "resource_limit_exceeded"
}

/// A `Host` alias from the owner's `~/.ssh/config`. Importing creates a row whose address is the alias.
public struct SSHImportAlias: Sendable, Codable, Equatable {
  public let alias: String
  public let sourceFile: String
  public let line: Int
  public let alreadyImported: Bool

  public init(alias: String, sourceFile: String, line: Int, alreadyImported: Bool) {
    self.alias = alias
    self.sourceFile = sourceFile
    self.line = line
    self.alreadyImported = alreadyImported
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
