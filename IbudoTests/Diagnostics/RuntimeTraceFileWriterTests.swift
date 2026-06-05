import IbudoDiagnostics
import XCTest

final class RuntimeTraceFileWriterTests: XCTestCase {
  private var tempRoot: URL!

  override func setUpWithError() throws {
    tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-trace-writer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: tempRoot)
  }

  func testCreatesDirectoryAndWritesLines() throws {
    let url = tempRoot.appendingPathComponent("Logs/Ibudo/runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(traceURL: url, limits: .default)

    writer.enqueue("{\"name\":\"one\"}")
    writer.flushForTesting()

    let contents = try String(contentsOf: url, encoding: .utf8)
    XCTAssertEqual(contents, "{\"name\":\"one\"}\n")
  }

  func testRotatesWhenActiveFileExceedsLimit() throws {
    let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(
      traceURL: url,
      limits: RuntimeTraceWriterLimits(
        activeFileMaxBytes: 24, pendingLineLimit: 10, rotatedFileHardLimit: 16)
    )

    writer.enqueue("{\"name\":\"one\"}")
    writer.enqueue("{\"name\":\"two\"}")
    writer.flushForTesting()

    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
  }

  func testPreservesMultipleRotatedFilesWhenLimitAllows() {
    let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(
      traceURL: url,
      limits: RuntimeTraceWriterLimits(
        activeFileMaxBytes: 3, pendingLineLimit: 10, rotatedFileHardLimit: 8)
    )

    for _ in 0..<5 {
      writer.enqueue("x")
    }
    writer.flushForTesting()

    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("2").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("3").path))
  }

  func testRotationPrunesOldestRotatedFilesByHardLimit() {
    let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(
      traceURL: url,
      limits: RuntimeTraceWriterLimits(
        activeFileMaxBytes: 3, pendingLineLimit: 10, rotatedFileHardLimit: 2)
    )

    for _ in 0..<6 {
      writer.enqueue("x")
    }
    writer.flushForTesting()

    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("2").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathExtension("3").path))
  }

  func testPruneKeepsNewestRotatedFilesAndRemovesOlder() {
    let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(
      traceURL: url,
      limits: RuntimeTraceWriterLimits(
        activeFileMaxBytes: 3, pendingLineLimit: 10, rotatedFileHardLimit: 8)
    )

    for _ in 0..<7 {
      writer.enqueue("x")
    }
    writer.flushForTesting()
    writer.pruneForTesting(
      now: Date(timeIntervalSince1970: 1_800_000_000),
      policy: RuntimeTraceRetentionPolicy(retentionDays: 10_000, rotatedFileHardLimit: 2)
    )

    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("2").path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathExtension("3").path))
  }

  func testBackupRotatedLikeFilesAreIgnoredByRotation() throws {
    let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
    let backupURL = tempRoot.appendingPathComponent("runtime.trace.ndjson.backup.1")
    let existingRotatedURL = url.appendingPathExtension("1")
    try "existing rotated\n".write(to: existingRotatedURL, atomically: true, encoding: .utf8)
    try "backup data\n".write(to: backupURL, atomically: true, encoding: .utf8)

    let writer = RuntimeTraceFileWriter(
      traceURL: url,
      limits: RuntimeTraceWriterLimits(
        activeFileMaxBytes: 2, pendingLineLimit: 10, rotatedFileHardLimit: 8)
    )
    writer.enqueue("x")
    writer.enqueue("y")
    writer.flushForTesting()

    XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.appendingPathExtension("2").path))
  }

  func testDropsPendingLinesAboveLimit() {
    let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(
      traceURL: url,
      limits: RuntimeTraceWriterLimits(
        activeFileMaxBytes: 1_024, pendingLineLimit: 2, rotatedFileHardLimit: 16)
    )
    writer.setFlushSuspendedForTesting(true)

    writer.enqueue("one")
    writer.enqueue("two")
    writer.enqueue("three")

    XCTAssertEqual(writer.backlogSnapshotForTesting().pending, 2)
    XCTAssertEqual(writer.backlogSnapshotForTesting().dropped, 1)
  }

  func testPrunesOldRotatedFilesByRetention() throws {
    let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
    let oldURL = url.appendingPathExtension("1")
    try "old\n".write(to: oldURL, atomically: true, encoding: .utf8)
    let oldDate = Date(timeIntervalSince1970: 1_700_000_000)
    try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldURL.path)

    let writer = RuntimeTraceFileWriter(traceURL: url, limits: .default)
    writer.pruneForTesting(
      now: Date(timeIntervalSince1970: 1_800_000_000),
      policy: RuntimeTraceRetentionPolicy(retentionDays: 1)
    )

    XCTAssertFalse(FileManager.default.fileExists(atPath: oldURL.path))
  }
}
