import Foundation
import IbudoDiagnostics
import XCTest

final class RuntimeTraceRecorderTests: XCTestCase {
  func testFinishingSpanWritesSanitizedNDJSONLine() throws {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    let span = recorder.startSpan(
      name: "action.dispatch",
      category: RuntimeTraceCategory.action
    )
    span.addEvent(
      name: "activity_event.appended",
      attributes: ["token": RuntimeTraceAttributeValue.string("secret")]
    )
    span.finish(
      status: RuntimeTraceStatus.succeeded,
      attributes: ["action.id": RuntimeTraceAttributeValue.string("terminal.clear")]
    )

    let line = try XCTUnwrap(sink.lines.first)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    XCTAssertEqual(object["name"] as? String, "action.dispatch")
    XCTAssertEqual(object["status"] as? String, "succeeded")

    let events = try XCTUnwrap(object["events"] as? [[String: Any]])
    let event = try XCTUnwrap(events.first)
    let eventAttributes = try XCTUnwrap(event["attributes"] as? [String: Any])
    XCTAssertEqual(eventAttributes["token"] as? String, "[REDACTED]")
    XCTAssertFalse(line.contains("\"secret\""))
  }

  func testChildSpanUsesParentTraceID() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
    let parent = recorder.startSpan(name: "startup.runtime", category: RuntimeTraceCategory.startup)
    let child = recorder.startSpan(
      name: "action.dispatch",
      category: RuntimeTraceCategory.action,
      parent: parent.context
    )

    XCTAssertEqual(parent.context.traceID, child.context.traceID)
    XCTAssertEqual(child.context.parentSpanID, parent.context.spanID)
  }

  func testWithSpanRecordsFailure() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    XCTAssertThrowsError(
      try recorder.withSpan(name: "startup.storage", category: RuntimeTraceCategory.startup) {
        throw SampleError.storage
      }
    )

    XCTAssertTrue(sink.lines.first?.contains("\"status\":\"failed\"") == true)
    XCTAssertTrue(sink.lines.first?.contains("SampleError.storage") == true)
  }

  func testWithSpanRecordsCancellation() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    XCTAssertThrowsError(
      try recorder.withSpan(name: "async.git_refresh", category: RuntimeTraceCategory.asyncService)
      {
        throw CancellationError()
      }
    )

    XCTAssertTrue(sink.lines.first?.contains("\"status\":\"cancelled\"") == true)
  }

  func testWithAsyncSpanRecordsSuccess() async throws {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    let result = try await recorder.withAsyncSpan(
      name: "startup.storage",
      category: RuntimeTraceCategory.storage
    ) {
      try await Task.sleep(nanoseconds: 1)
      return "done"
    }

    XCTAssertEqual(result, "done")
    XCTAssertTrue(sink.lines.first?.contains("\"status\":\"succeeded\"") == true)
  }

  func testWithAsyncSpanRecordsFailure() async throws {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    do {
      _ = try await recorder.withAsyncSpan(name: "async.git_refresh", category: .asyncService) {
        throw SampleError.storage
      }
    } catch {
      // expected
    }

    XCTAssertTrue(sink.lines.first?.contains("\"status\":\"failed\"") == true)
    XCTAssertTrue(sink.lines.first?.contains("storage") == true)
  }

  func testWithAsyncSpanRecordsCancellation() async throws {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    do {
      _ = try await recorder.withAsyncSpan(
        name: "async.git_refresh",
        category: RuntimeTraceCategory.asyncService
      ) {
        throw CancellationError()
      }
    } catch {
      // expected
    }

    XCTAssertTrue(sink.lines.first?.contains("\"status\":\"cancelled\"") == true)
  }

  func testCancelRecordsCancelledStatus() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
    let span = recorder.startSpan(
      name: "async.git_refresh", category: RuntimeTraceCategory.asyncService)

    span.cancel(attributes: ["task.id": RuntimeTraceAttributeValue.string("task-1")])

    XCTAssertTrue(sink.lines.first?.contains("\"status\":\"cancelled\"") == true)
  }

  func testFinishingSpanTwiceEmitsOneLineOnly() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
    let span = recorder.startSpan(name: "startup.runtime", category: RuntimeTraceCategory.startup)

    span.finish(status: RuntimeTraceStatus.succeeded)
    span.finish(status: RuntimeTraceStatus.failed)

    XCTAssertEqual(sink.lines.count, 1)
  }

  func testWriterInitializerWritesToFile() throws {
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "ibudo-runtime-trace-recorder-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let writer = RuntimeTraceFileWriter(
      traceURL: tempRoot.appendingPathComponent("runtime.trace.ndjson"))
    let recorder = RuntimeTraceRecorder(writer: writer)

    let span = recorder.startSpan(name: "startup.storage", category: RuntimeTraceCategory.storage)
    span.finish(status: .succeeded)
    writer.flushForTesting()

    let contents = try String(contentsOf: tempRoot.appendingPathComponent("runtime.trace.ndjson"))
    XCTAssertTrue(contents.contains("\"name\":\"startup.storage\""))
  }

  func testFallbackRecordingUsesSafeStaticValues() throws {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    let span = recorder.startSpan(
      name: "sensitive.secret.span",
      category: RuntimeTraceCategory.storage,
      attributes: [
        "api_token": .string("secret-token-abc"),
        "metric": .number(Double.nan),
      ]
    )
    span.finish(status: .succeeded)

    let line = try XCTUnwrap(sink.lines.first)
    XCTAssertFalse(line.contains("sensitive.secret.span"))
    XCTAssertFalse(line.contains("secret-token-abc"))
    XCTAssertTrue(line.contains("\"name\":\"runtime_trace.record_failed\""))
    XCTAssertTrue(line.contains("\"status\":\"failed\""))
    XCTAssertTrue(line.contains("\"category\":\"diagnostics\""))
    XCTAssertTrue(line.contains("\"diagnostic.code\":\"runtime_trace.record_failed\""))
  }

  func testConcurrentCompletionEmitsSingleLine() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
    let span = recorder.startSpan(name: "async.storage", category: .storage)
    let queue = DispatchQueue(label: "ibudo.test.runtime.trace.recorder", attributes: .concurrent)
    let group = DispatchGroup()

    for index in 0..<64 {
      group.enter()
      queue.async(group: group) {
        if index.isMultiple(of: 3) {
          span.finish(status: .succeeded)
        } else if index.isMultiple(of: 2) {
          span.fail(error: SampleError.storage)
        } else {
          span.cancel(attributes: ["attempt": .number(Double(index))])
        }
        group.leave()
      }
    }

    XCTAssertEqual(group.wait(timeout: .now() + .seconds(2)), .success)
    XCTAssertEqual(sink.lines.count, 1)
  }
}

private enum SampleError: Error {
  case storage
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private var storedLines: [String] = []
  private let lock = NSLock()

  func enqueue(_ line: String) {
    lock.lock()
    storedLines.append(line)
    lock.unlock()
  }

  var lines: [String] {
    lock.lock()
    let snapshot = storedLines
    lock.unlock()
    return snapshot
  }
}
