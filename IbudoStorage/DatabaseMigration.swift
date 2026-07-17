import Foundation

public struct DatabaseMigration: Equatable, Sendable {
  public let version: Int
  public let identifier: String
  public let statements: [String]

  public init(version: Int, identifier: String, statements: [String]) {
    self.version = version
    self.identifier = identifier
    self.statements = statements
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
  ]
}

public struct MigrationResult: Equatable, Sendable {
  public let schemaVersion: Int
  public let appliedMigrations: [DatabaseMigration]
  public let pendingMigrations: [DatabaseMigration]
}
