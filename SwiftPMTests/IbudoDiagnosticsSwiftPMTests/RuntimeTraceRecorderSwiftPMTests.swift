import Foundation
import IbudoDiagnostics
import Testing

@Suite("RuntimeTraceRecorderSwiftPMTests")
struct RuntimeTraceRecorderSwiftPMTests {
  @Test
  func finishingSpanWritesSanitizedNDJSONLine() throws {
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
      attributes: ["action.id": RuntimeTraceAttributeValue.string("terminal.reload_config")]
    )

    let line = try #require(sink.lines.first)
    let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    #expect(object["name"] as? String == "action.dispatch")
    #expect(object["status"] as? String == "succeeded")

    let events = try #require(object["events"] as? [[String: Any]])
    let event = try #require(events.first)
    let eventAttributes = try #require(event["attributes"] as? [String: Any])
    #expect(eventAttributes["token"] as? String == "[REDACTED]")
    #expect(!line.contains("\"secret\""))
  }

  @Test
  func childSpanUsesParentTraceID() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
    let parent = recorder.startSpan(name: "startup.runtime", category: RuntimeTraceCategory.startup)
    let child = recorder.startSpan(
      name: "action.dispatch",
      category: RuntimeTraceCategory.action,
      parent: parent.context
    )

    #expect(parent.context.traceID == child.context.traceID)
    #expect(child.context.parentSpanID == parent.context.spanID)
  }

  @Test
  func withSpanRecordsFailure() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    do {
      _ = try recorder.withSpan(name: "startup.storage", category: RuntimeTraceCategory.startup) {
        throw SampleError.storage
      }
      Issue.record("Expected storage error")
    } catch {}

    #expect(sink.lines.first?.contains("\"status\":\"failed\"") == true)
    #expect(sink.lines.first?.contains("SampleError.storage") == true)
  }

  @Test
  func withSpanRecordsCancellation() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    do {
      _ = try recorder.withSpan(name: "async.git_refresh", category: RuntimeTraceCategory.asyncService) {
        throw CancellationError()
      }
      Issue.record("Expected cancellation error")
    } catch {}

    #expect(sink.lines.first?.contains("\"status\":\"cancelled\"") == true)
  }

  @Test
  func withAsyncSpanRecordsSuccess() async throws {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    let result = try await recorder.withAsyncSpan(
      name: "startup.storage",
      category: RuntimeTraceCategory.storage
    ) {
      try await Task.sleep(nanoseconds: 1)
      return "done"
    }

    #expect(result == "done")
    #expect(sink.lines.first?.contains("\"status\":\"succeeded\"") == true)
  }

  @Test
  func withAsyncSpanRecordsFailure() async throws {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    do {
      _ = try await recorder.withAsyncSpan(name: "async.git_refresh", category: .asyncService) {
        throw SampleError.storage
      }
    } catch {}

    #expect(sink.lines.first?.contains("\"status\":\"failed\"") == true)
    #expect(sink.lines.first?.contains("storage") == true)
  }

  @Test
  func withAsyncSpanRecordsCancellation() async throws {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)

    do {
      _ = try await recorder.withAsyncSpan(
        name: "async.git_refresh",
        category: RuntimeTraceCategory.asyncService
      ) {
        throw CancellationError()
      }
    } catch {}

    #expect(sink.lines.first?.contains("\"status\":\"cancelled\"") == true)
  }

  @Test
  func cancelRecordsCancelledStatus() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
    let span = recorder.startSpan(
      name: "async.git_refresh", category: RuntimeTraceCategory.asyncService)

    span.cancel(attributes: ["task.id": RuntimeTraceAttributeValue.string("task-1")])

    #expect(sink.lines.first?.contains("\"status\":\"cancelled\"") == true)
  }

  @Test
  func finishingSpanTwiceEmitsOneLineOnly() {
    let sink = InMemoryTraceLineSink()
    let recorder = RuntimeTraceRecorder(lineSink: sink.enqueue)
    let span = recorder.startSpan(name: "startup.runtime", category: RuntimeTraceCategory.startup)

    span.finish(status: RuntimeTraceStatus.succeeded)
    span.finish(status: RuntimeTraceStatus.failed)

    #expect(sink.lines.count == 1)
  }

  @Test
  func writerInitializerWritesToFile() throws {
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
    #expect(contents.contains("\"name\":\"startup.storage\""))
  }

  @Test
  func fallbackRecordingUsesSafeStaticValues() throws {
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

    let line = try #require(sink.lines.first)
    #expect(!line.contains("sensitive.secret.span"))
    #expect(!line.contains("secret-token-abc"))
    #expect(line.contains("\"name\":\"runtime_trace.record_failed\""))
    #expect(line.contains("\"status\":\"failed\""))
    #expect(line.contains("\"category\":\"diagnostics\""))
    #expect(line.contains("\"diagnostic.code\":\"runtime_trace.record_failed\""))
  }

  @Test
  func concurrentCompletionEmitsSingleLine() {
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

    #expect(group.wait(timeout: .now() + .seconds(2)) == .success)
    #expect(sink.lines.count == 1)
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
