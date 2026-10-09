import Foundation
import GRDB
import IbudoCore
import Testing
@testable import IbudoStorage

struct DiagnosticsReadSwiftPMTests {
  @Test func failuresAreBoundedFilteredNewestFirstAndSafe() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    defer { try? database.close() }
    let store = ActivityEventStore(database: database)
    let now = Date()
    let sentinel = "PRIVATE_SENTINEL"
    let drafts = (0..<60).map { index in
      ActivityEventDraft(
        id: "\(index)-" + sentinel, occurredAt: now.addingTimeInterval(Double(index)),
        category: .ssh, eventType: sentinel, severity: .error, status: .failed,
        summary: sentinel, message: sentinel, actionID: ActionID(sentinel),
        diagnosticCode: index == 59 ? "deadline" : sentinel,
        context: .init(paneTitle: sentinel, cwd: sentinel, repoPath: sentinel, hostAlias: sentinel),
        metadata: [sentinel: .string(sentinel)], traceID: sentinel, spanID: sentinel)
    }
    _ = try store.append(drafts + [
      .init(occurredAt: now.addingTimeInterval(100), category: .system, eventType: sentinel,
            severity: .error, status: .succeeded, summary: sentinel),
      .init(occurredAt: now.addingTimeInterval(101), category: .system, eventType: sentinel,
            severity: .error, status: .blocked, summary: sentinel),
    ])
    let reports = try await store.failedDiagnostics()
    #expect(reports.count == 50)
    #expect(reports.allSatisfy { $0.status == .failed })
    #expect(reports.first?.diagnosticCode == "deadline")
    #expect(reports.dropFirst().allSatisfy { $0.diagnosticCode == nil })
    #expect(reports.first!.occurredAt > reports.last!.occurredAt)
    #expect(abs(reports.last!.occurredAt.timeIntervalSince(now.addingTimeInterval(10))) < 0.01)
    #expect(!String(reflecting: reports).contains(sentinel))
  }

  @Test func equalTimestampsUseStableDescendingIDOrder() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    defer { try? database.close() }
    let store = ActivityEventStore(database: database)
    let now = Date()
    _ = try store.append([
      .init(id: "a", occurredAt: now, category: .ssh, eventType: "test", severity: .error,
            status: .failed, summary: "private"),
      .init(id: "z", occurredAt: now, category: .git, eventType: "test", severity: .error,
            status: .failed, summary: "private"),
    ])
    let reports = try await store.failedDiagnostics()
    #expect(reports.map(\.category) == [.git, .ssh])
  }

  @Test func emptyAndReadErrorAreDistinct() async throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = ActivityEventStore(database: database)
    #expect(try await store.failedDiagnostics().isEmpty)
    try database.close()
    await #expect(throws: (any Error).self) { try await store.failedDiagnostics() }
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
