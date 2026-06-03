import Foundation
import IbudoAppShell
import IbudoStorage

enum StorageLaunchBootstrap {
  static func bootstrap(
    bootstrapper: DatabaseBootstrapper = DatabaseBootstrapper(),
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) {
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
      "tables=\(summary.rowCounts.count)"
    ].joined(separator: " ")
  }

  static func failureDetail(_ error: Error) -> String {
    let nsError = error as NSError
    let domain = sanitizedToken(nsError.domain)

    return "error_domain=\(domain) error_code=\(nsError.code)"
  }

  private static func sanitizedToken(_ value: String) -> String {
    let allowedCharacters = CharacterSet(
      charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")

    return String(
      value.unicodeScalars.map { scalar in
        allowedCharacters.contains(scalar) ? Character(scalar) : "_"
      }
    )
  }
}
