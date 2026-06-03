import Foundation

public enum DatabaseRecoveryState: Equatable, Sendable {
  case opened
  case recovered(DatabaseRecoveryRecord)
}

public struct DatabaseBootstrapResult {
  public let database: AppDatabase
  public let databaseURL: URL
  public let schemaVersion: Int
  public let appliedMigrations: [DatabaseMigration]
  public let pendingMigrations: [DatabaseMigration]
  public let recoveryState: DatabaseRecoveryState
}
