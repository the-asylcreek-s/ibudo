import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices
import IbudoStorage

enum StorageLaunchBootstrap {
  static func bootstrap(
    bootstrapper: DatabaseBootstrapper,
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared,
    deferSummaryToOwner: Bool = false
  ) throws -> DatabaseBootstrapResult {
    do {
      let result = try bootstrapper.bootstrap()
      if !deferSummaryToOwner {
        let summary = try DatabaseSummaryStore(database: result.database).launchSummary()
        recordSummary(summaryDetail(summary), recovery: result.recoveryState, recorder: recorder)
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

  static func openClient(
    beside hostDatabaseURL: URL, hostGeneration: String? = nil, importLegacy: Bool = true,
    recorder: AppLifecycleRecording
  ) throws -> AppDatabase {
    try ClientDatabase.open(
      beside: hostDatabaseURL, hostGeneration: hostGeneration, importLegacy: importLegacy
    ) { backupURL in
      recorder.record(.storageBootstrapRecovered("database=client backup=\(backupURL.lastPathComponent)"))
    }
  }

  @MainActor
  static func recordOwnerSummary(
    status: ServerStorageStatus, clientDatabase: AppDatabase, recorder: AppLifecycleRecording
  ) {
    do {
      let clientSummary = try DatabaseSummaryStore(clientDatabase: clientDatabase).launchSummary()
      let detail = [
        "schema_version=\(status.schemaVersion)",
        "applied_migrations=\(status.appliedMigrationVersions.count)",
        "tables=\(status.tableCount)",
        "viewer_schema_version=\(clientSummary.schemaVersion)",
        "viewer_tables=\(clientSummary.tableCount)",
      ].joined(separator: " ")
      if status.recovered == true {
        recorder.record(.storageBootstrapRecovered(detail))
      } else {
        recorder.record(.storageBootstrapOpened(detail))
      }
    } catch {
      recorder.record(.warning("server.storage_status.read_failed " + failureDetail(error)))
    }
  }

  private static func recordSummary(
    _ detail: String, recovery: DatabaseRecoveryState, recorder: AppLifecycleRecording
  ) {
    switch recovery {
    case .opened: recorder.record(.storageBootstrapOpened(detail))
    case .recovered: recorder.record(.storageBootstrapRecovered(detail))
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
