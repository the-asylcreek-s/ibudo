import Foundation
import IbudoAppShell
import IbudoStorage

enum StorageLaunchBootstrap {
  static func bootstrap(
    bootstrapper: DatabaseBootstrapper = DatabaseBootstrapper(),
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) -> DatabaseBootstrapResult {
    do {
      let result = try bootstrapper.bootstrap()
      let summary = try DatabaseSummaryStore(database: result.database).summary(
        databaseURL: result.databaseURL,
        recoveryState: result.recoveryState
      )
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
      fatalError("Storage bootstrap failed: \(detail)")
    }
  }

  static func summaryDetail(_ summary: DatabaseSummary) -> String {
    [
      "schema_version=\(summary.schemaVersion)",
      "applied_migrations=\(summary.appliedMigrationVersions.count)",
      "pending_migrations=\(summary.pendingMigrationVersions.count)",
      "tables=\(summary.rowCounts.count)",
    ].joined(separator: " ")
  }

  static func failureDetail(_ error: Error) -> String {
    LaunchFailureDetail.format(error)
  }
}
