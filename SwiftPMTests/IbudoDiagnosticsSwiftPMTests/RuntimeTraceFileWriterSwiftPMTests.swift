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
  func recordsAreEncodedOnTheWriterQueueExactlyAsTheLineSinkWould() async throws {
    try await withTempRootAsync { root in
      let url = root.appendingPathComponent("runtime.trace.ndjson")
      let writer = RuntimeTraceFileWriter(traceURL: url)
      let lines = LockedLines()
      let viaWriter = RuntimeTraceRecorder(writer: writer)
      let viaSink = RuntimeTraceRecorder(lineSink: { lines.append($0) })
      for recorder in [viaWriter, viaSink] {
        recorder.startSpan(
          name: "secret.span", category: .action,
          attributes: ["api_token": .string("secret-token-value"), "ok": .bool(true), "bad": .number(.nan)]
        ).finish()
        recorder.startSpan(
          name: "plain", category: .storage, attributes: ["n": .number(2)],
          startedAt: Date(timeIntervalSince1970: 1)
        ).finish()
      }
      await writer.flush()

      let written = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
      #expect(written.count == 2)
      #expect(written[0].contains("runtime_trace.record_failed"))
      #expect(!written[0].contains("secret-token-value"))
      #expect(written[1].contains("\"name\":\"plain\""))
      #expect(lines.values.count == 2)
      #expect(lines.values[0].contains("runtime_trace.record_failed"))
    }
  }

  @Test
  func thousandRecordsShareBatchedWritesAndKeepOrder() async throws {
    try await withTempRootAsync { root in
      let url = root.appendingPathComponent("runtime.trace.ndjson")
      let writer = RuntimeTraceFileWriter(
        traceURL: url,
        limits: RuntimeTraceWriterLimits(
          activeFileMaxBytes: 8 * 1_024 * 1_024, pendingLineLimit: 4_096, rotatedFileHardLimit: 4))
      let recorder = RuntimeTraceRecorder(writer: writer)
      for index in 0..<1_000 {
        recorder.startSpan(name: "event-\(index)", category: .action).finish()
      }
      await writer.flush()

      let names = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { line in
        try #require(
          JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])["name"] as? String
      }
      #expect(names == (0..<1_000).map { "event-\($0)" })
      #expect(writer.healthSnapshot().writeState == .available)
    }
  }

  @Test
  func batchTimerWritesWithoutAnExplicitFlush() throws {
    try withTempRoot { root in
      let url = root.appendingPathComponent("runtime.trace.ndjson")
      let writer = RuntimeTraceFileWriter(traceURL: url)
      writer.enqueue("timer")

      let deadline = Date().addingTimeInterval(5)
      while Date() < deadline,
        (try? String(contentsOf: url, encoding: .utf8)) != "timer\n"
      {
        Thread.sleep(forTimeInterval: 0.005)
      }

      let contents = try String(contentsOf: url, encoding: .utf8)
      #expect(contents == "timer\n")
    }
  }

  @Test
  func openHandleSurvivesFlushesAndRecoversWhenTheFileIsReplaced() throws {
    try withTempRoot { root in
      let url = root.appendingPathComponent("runtime.trace.ndjson")
      let writer = RuntimeTraceFileWriter(traceURL: url)
      writer.enqueue("one")
      writer.flushForTesting()
      writer.enqueue("two")
      writer.flushForTesting()
      #expect(try String(contentsOf: url, encoding: .utf8) == "one\ntwo\n")

      try FileManager.default.removeItem(at: url)
      writer.enqueue("three")
      writer.flushForTesting()

      #expect(try String(contentsOf: url, encoding: .utf8) == "three\n")
      #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
    }
  }

  @Test
  func rotationWithinOneBatchKeepsEveryLineInOrder() throws {
    try withTempRoot { root in
      let url = root.appendingPathComponent("runtime.trace.ndjson")
      let writer = RuntimeTraceFileWriter(
        traceURL: url,
        limits: RuntimeTraceWriterLimits(
          activeFileMaxBytes: 5, pendingLineLimit: 10, rotatedFileHardLimit: 8))
      for line in ["aa", "bb", "cc", "dd"] { writer.enqueue(line) }
      writer.flushForTesting()

      let contents = try (0...3).map { index in
        try String(
          contentsOf: index == 0 ? url : url.appendingPathExtension(String(index)), encoding: .utf8)
      }
      #expect(contents == ["dd\n", "cc\n", "bb\n", "aa\n"])
    }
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

  private func withTempRootAsync(_ body: (URL) async throws -> Void) async throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-trace-writer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    try await body(tempRoot)
  }

  private func withTempRoot(_ body: (URL) throws -> Void) throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-trace-writer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    try body(tempRoot)
  }
}

private final class LockedLines: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []

  var values: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }

  func append(_ line: String) {
    lock.lock()
    storage.append(line)
    lock.unlock()
  }
}
