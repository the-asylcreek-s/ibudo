import Foundation

public struct DatabaseMigration: Equatable, Sendable {
  public let version: Int
  public let identifier: String
  public let statements: [String]
  public let conditionalStatements: [DatabaseMigrationConditionalStatement]

  public init(
    version: Int,
    identifier: String,
    statements: [String],
    conditionalStatements: [DatabaseMigrationConditionalStatement] = []
  ) {
    self.version = version
    self.identifier = identifier
    self.statements = statements
    self.conditionalStatements = conditionalStatements
  }

  public static let defaultMigrations: [DatabaseMigration] = [
    .initialSchema,
    .commandUsageSchema,
    .activityEventsSchema,
    .workspaceSessionSchema,
    .fileSearchIndexSchema,
    .fileSearchIndexMembershipInvalidation,
    .sshProfileSchema,
    .sshProfileLaunchAttemptSchema,
    .sshCredentialSchema,
    .sshCredentialFixedPolicyCleanup,
    .sshProfileTransportOptions,
    .sessionResetCleanup,
  ]
}

public struct DatabaseMigrationConditionalStatement: Equatable, Sendable {
  public let table: String
  public let column: String
  public let statement: String

  public init(table: String, column: String, statement: String) {
    self.table = table
    self.column = column
    self.statement = statement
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
