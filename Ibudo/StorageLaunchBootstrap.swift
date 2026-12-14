import Foundation
import IbudoAppShell
import IbudoCore
import IbudoServices
import IbudoStorage

enum StorageLaunchBootstrap {
  static func openClient(
    beside hostDatabaseURL: URL, hostGeneration: String? = nil,
    recorder: AppLifecycleRecording
  ) throws -> AppDatabase {
    try ClientDatabase.open(beside: hostDatabaseURL, hostGeneration: hostGeneration) { backupURL in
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

  static func failureDetail(_ error: Error) -> String {
    LaunchFailureDetail.format(error)
  }
}
