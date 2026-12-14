import Foundation
import GRDB
import IbudoCore
import Testing
@testable import IbudoStorage

struct DiagnosticsReadSwiftPMTests {
  @Test func databaseSummaryReadErrorIsDistinctFromSuccess() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    try database.close()
    await #expect(throws: (any Error).self) {
      try await DatabaseSummaryStore(database: database).diagnostics(recoveryState: .opened)
    }
  }

  @Test func databaseReportOmitsRecoverySecretsAndDoesNotInventPendingMigrations() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    defer { try? database.close() }
    let secret = URL(fileURLWithPath: "/PRIVATE_SENTINEL")
    let recovery = DatabaseRecoveryRecord(originalDatabaseURL: secret, movedDatabaseURL: secret,
                                          metadataURL: secret, reason: "PRIVATE_SENTINEL", createdAt: Date())
    let store = DatabaseSummaryStore(database: database)
    let report = try await store.diagnostics(recoveryState: .recovered(recovery))
    #expect(report.recoveryState == .recovered)
    #expect(report.pendingMigrationVersions == nil)
    #expect(report.schemaVersion == DatabaseMigration.defaultMigrations.map(\.version).max())
    #expect(report.appliedMigrationVersions == DatabaseMigration.defaultMigrations.map(\.version))
    #expect(report.rowCounts["ssh_profiles"] == 0)
    #expect(report.rowCounts["ssh_credentials"] == 0)
    #expect(report.rowCounts["ssh_credential_pending_deletions"] == 0)
    #expect(!String(reflecting: report).contains("PRIVATE_SENTINEL"))
    let planned = try await store.diagnostics(recoveryState: .opened, pendingMigrationVersions: [11])
    #expect(planned.pendingMigrationVersions == [11])
  }
}
