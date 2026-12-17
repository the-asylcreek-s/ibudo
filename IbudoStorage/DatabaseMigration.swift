import Foundation

public struct DatabaseMigration: Equatable, Sendable {
  public let version: Int
  public let identifier: String
  public let statements: [String]

  public init(
    version: Int,
    identifier: String,
    statements: [String]
  ) {
    self.version = version
    self.identifier = identifier
    self.statements = statements
  }
}

public struct MigrationResult: Equatable, Sendable {
  public let schemaVersion: Int
  public let appliedMigrations: [DatabaseMigration]
  public let pendingMigrations: [DatabaseMigration]
}

extension DatabaseMigration {
  public static let sessionResetCleanup = DatabaseMigration(
    version: 12,
    identifier: "session_reset_cleanup",
    statements: ["CREATE TABLE session_reset_terminals (id TEXT PRIMARY KEY NOT NULL)"]
  )
}
