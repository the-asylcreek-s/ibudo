import Foundation
import IbudoAppShell
import IbudoStorage

enum StorageLaunchBootstrap {
  static func bootstrap(
    bootstrapper: DatabaseBootstrapper,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) throws -> DatabaseBootstrapResult {
    do {
      let result = try bootstrapper.bootstrap()
      let summary = try DatabaseSummaryStore(database: result.database).launchSummary()
      let detail = summaryDetail(summary)

      switch result.recoveryState {
      case .opened:
        recorder.record(.storageBootstrapOpened(detail))
      case .recovered:
        recorder.record(.storageBootstrapRecovered(detail))
      }
      return result
    } catch {
      let detail = failureDetail(error)
      recorder.record(.storageBootstrapFailed(detail))
      if let error = error as? NewerDatabaseSchemaError {
        throw error
      }
      fatalError("Storage bootstrap failed: \(detail)")
    }
  }

  static func summaryDetail(_ summary: DatabaseSummary) -> String {
    [
      "schema_version=\(summary.schemaVersion)",
      "applied_migrations=\(summary.appliedMigrationVersions.count)",
      "pending_migrations=\(summary.pendingMigrationVersions.count)",
      "tables=\(summary.tableCount)",
    ].joined(separator: " ")
  }

  static func failureDetail(_ error: Error) -> String {
    LaunchFailureDetail.format(error)
  }
}
