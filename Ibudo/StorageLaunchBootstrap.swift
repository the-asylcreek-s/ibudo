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

  @MainActor
  static func recordOwnerSummary(
    client: ServerServiceClient, owner: ServerIdentity, viewerDatabase: AppDatabase,
    storage: DatabaseBootstrapResult, recorder: AppLifecycleRecording
  ) async {
    do {
      let host = try await ServerStorageStatus.read(client: client, owner: owner)
      let viewer = try DatabaseSummaryStore(viewerDatabase: viewerDatabase).launchSummary()
      let detail = [
        "schema_version=\(host.schemaVersion)",
        "applied_migrations=\(host.appliedMigrationVersions.count)",
        "pending_migrations=\(storage.pendingMigrations.count)",
        "tables=\(host.tableCount)",
        "viewer_schema_version=\(viewer.schemaVersion)",
        "viewer_tables=\(viewer.tableCount)",
      ].joined(separator: " ")
      recordSummary(detail, recovery: storage.recoveryState, recorder: recorder)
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
