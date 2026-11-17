import Foundation
import IbudoDiagnostics
import Testing

@Suite("RuntimeTraceFileWriterSwiftPMTests")
struct RuntimeTraceFileWriterSwiftPMTests {
  @Test
  func asyncFlushWritesQueuedQuitTraceBeforeReturning() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-quit-trace-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(traceURL: url)
    writer.setFlushSuspendedForTesting(true)
    let recorder = RuntimeTraceRecorder(writer: writer)
    let span = recorder.startSpan(name: "app.quit", category: .action)
    span.finish(attributes: ["outcome": .string("ready_to_terminate")])

    await writer.flush()

    let contents = try String(contentsOf: url, encoding: .utf8)
    #expect(contents.contains("ready_to_terminate"))
    #expect(writer.healthSnapshot().pendingLineCount == 0)
  }

  @Test
  func asyncFlushIncludesCompletedConcurrentEnqueues() async throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-quit-trace-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("runtime.trace.ndjson")
    let writer = RuntimeTraceFileWriter(traceURL: url)
    await withTaskGroup(of: Void.self) { group in
      for index in 0..<100 {
        group.addTask { writer.enqueue("line-\(index)") }
      }
    }

    await writer.flush()

    let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    #expect(Set(lines) == Set((0..<100).map { "line-\($0)" }))
    #expect(writer.healthSnapshot().pendingLineCount == 0)
  }

  @Test
  func createsDirectoryAndWritesLines() throws {
    try withTempRoot { tempRoot in
      let url = tempRoot.appendingPathComponent("Logs/Ibudo/runtime.trace.ndjson")
      let writer = RuntimeTraceFileWriter(traceURL: url, limits: .default)

      writer.enqueue("{\"name\":\"one\"}")
      writer.flushForTesting()

      let contents = try String(contentsOf: url, encoding: .utf8)
      #expect(contents == "{\"name\":\"one\"}\n")
    }
  }

  @Test
  func rotatesWhenActiveFileExceedsLimit() throws {
    try withTempRoot { tempRoot in
      let url = tempRoot.appendingPathComponent("runtime.trace.ndjson")
      let writer = RuntimeTraceFileWriter(
        traceURL: url,
        limits: RuntimeTraceWriterLimits(
          activeFileMaxBytes: 24, pendingLineLimit: 10, rotatedFileHardLimit: 16)
      )

      writer.enqueue("{\"name\":\"one\"}")
      writer.enqueue("{\"name\":\"two\"}")
      writer.flushForTesting()

      #expect(FileManager.default.fileExists(atPath: url.path))
      #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
    }
  }

  @Test
  func preservesMultipleRotatedFilesWhenLimitAllows() throws {
    try withTempRoot { tempRoot in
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

      #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
      #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("2").path))
      #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("3").path))
    }
  }

  @Test
  func rotationPrunesOldestRotatedFilesByHardLimit() throws {
    try withTempRoot { tempRoot in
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

      #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
      #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("2").path))
      #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("3").path))
    }
  }

  @Test
  func pruneKeepsNewestRotatedFilesAndRemovesOlder() throws {
    try withTempRoot { tempRoot in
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

      #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
      #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("2").path))
      #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("3").path))
    }
  }

  @Test
  func backupRotatedLikeFilesAreIgnoredByRotation() throws {
    try withTempRoot { tempRoot in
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

      #expect(FileManager.default.fileExists(atPath: backupURL.path))
      #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("1").path))
      #expect(FileManager.default.fileExists(atPath: url.appendingPathExtension("2").path))
    }
  }

  @Test
  func dropsPendingLinesAboveLimit() throws {
    try withTempRoot { tempRoot in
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

      #expect(writer.backlogSnapshotForTesting().pending == 2)
      #expect(writer.backlogSnapshotForTesting().dropped == 1)
    }
  }

  @Test
  func prunesOldRotatedFilesByRetention() throws {
    try withTempRoot { tempRoot in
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

      #expect(!FileManager.default.fileExists(atPath: oldURL.path))
    }
  }

  @Test(arguments: [false, true])
  func writesAndRotatesOwnerOnlyFiles(existing: Bool) throws {
    try withTempRoot { root in
      let url = root.appendingPathComponent("runtime.trace.ndjson")
      let files = FileManager.default
      let rotated = url.appendingPathExtension("1")
      if existing {
        for file in [url, rotated] {
          try "x\n".write(to: file, atomically: true, encoding: .utf8)
          try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        }
      }

      let writer = RuntimeTraceFileWriter(
        traceURL: url,
        limits: RuntimeTraceWriterLimits(
          activeFileMaxBytes: 4, pendingLineLimit: 10, rotatedFileHardLimit: 16))
      writer.enqueue("y")
      writer.flushForTesting()
      #expect(try files.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)

      writer.enqueue("z")
      writer.enqueue("w")
      writer.flushForTesting()
      let expected = existing ? [url, rotated, url.appendingPathExtension("2")] : [url, rotated]
      for file in expected {
        #expect(try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
      }
    }
  }

  @Test
  func startupPruneTightensExistingTraceFiles() throws {
    try withTempRoot { root in
      let url = root.appendingPathComponent("runtime.trace.ndjson")
      let files = FileManager.default
      let existing = [url, url.appendingPathExtension("1")]
      for file in existing {
        try "x\n".write(to: file, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
      }

      let writer = RuntimeTraceFileWriter(traceURL: url)
      writer.pruneForTesting(policy: RuntimeTraceRetentionPolicy(retentionDays: 1))
      for file in existing {
        #expect(try files.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
      }
    }
  }

  private func withTempRoot(_ body: (URL) throws -> Void) throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-trace-writer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    try body(tempRoot)
  }
}
