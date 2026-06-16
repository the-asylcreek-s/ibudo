import IbudoAppShell
import IbudoDiagnostics
import XCTest

@testable import IbudoDebug
@testable import IbudoStorage

final class StorageLaunchBootstrapTests: XCTestCase {
  func testSummaryDetailDoesNotExposeDatabasePath() {
    let summary = DatabaseSummary(
      databaseURL: URL(
        fileURLWithPath: "/Users/example/Library/Application Support/Ibudo/ibudo.sqlite"),
      schemaVersion: 1,
      appliedMigrationVersions: [1],
      pendingMigrationVersions: [],
      rowCounts: ["schema_migrations": 1, "session_windows": 0],
      recoveryState: .opened
    )

    let detail = StorageLaunchBootstrap.summaryDetail(summary)

    XCTAssertEqual(
      detail,
      "schema_version=1 applied_migrations=1 pending_migrations=0 tables=2"
    )
    XCTAssertFalse(detail.contains("/Users/example"))
    XCTAssertFalse(detail.contains("Application Support"))
  }

  func testFailureDetailDoesNotExposeDatabasePath() {
    let error = NSError(
      domain: "GRDB.DatabaseError",
      code: 14,
      userInfo: [
        NSLocalizedDescriptionKey:
          "unable to open /Users/example/Library/Application Support/Ibudo/ibudo.sqlite"
      ]
    )

    let detail = StorageLaunchBootstrap.failureDetail(error)

    XCTAssertEqual(detail, "error_domain=GRDB.DatabaseError error_code=14")
    XCTAssertFalse(detail.contains("/Users/example"))
    XCTAssertFalse(detail.contains("Application Support"))
  }

  func testStorageLifecycleRecorderWritesStartupTrace() {
    let sink = InMemoryTraceLineSink()
    let traceRecorder = RuntimeTraceRecorder(lineSink: { sink.enqueue($0) })
    let recorder = DiagnosticLifecycleRecorder(traceRecorder: traceRecorder)
    let summary = DatabaseSummary(
      databaseURL: URL(fileURLWithPath: "/tmp/ibudo.sqlite"),
      schemaVersion: 1,
      appliedMigrationVersions: [1],
      pendingMigrationVersions: [],
      rowCounts: ["schema_migrations": 1],
      recoveryState: .opened
    )

    recorder.record(
      LifecycleEvent.storageBootstrapOpened(StorageLaunchBootstrap.summaryDetail(summary)))

    XCTAssertTrue(sink.lines.contains { $0.contains("\"category\":\"startup\"") })
    XCTAssertTrue(sink.lines.contains { $0.contains("lifecycle.storage.bootstrap") })
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
