import Foundation

public enum DatabaseRecoveryState: Equatable, Sendable {
  case opened
  case recovered(DatabaseRecoveryRecord)
}

public struct DatabaseBootstrapResult {
  public let database: AppDatabase
  public let databaseURL: URL
  public let databaseGeneration: String
  public let schemaVersion: Int
  public let appliedMigrations: [DatabaseMigration]
  public let pendingMigrations: [DatabaseMigration]
  public let recoveryState: DatabaseRecoveryState

  public init(
    database: AppDatabase, databaseURL: URL, databaseGeneration: String = "",
    schemaVersion: Int, appliedMigrations: [DatabaseMigration],
    pendingMigrations: [DatabaseMigration], recoveryState: DatabaseRecoveryState
  ) {
    self.database = database
    self.databaseURL = databaseURL
    self.databaseGeneration = databaseGeneration
    self.schemaVersion = schemaVersion
    self.appliedMigrations = appliedMigrations
    self.pendingMigrations = pendingMigrations
    self.recoveryState = recoveryState
  }
}
