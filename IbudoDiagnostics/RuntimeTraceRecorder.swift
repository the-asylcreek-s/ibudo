import Foundation

public final class RuntimeTraceRecorder: @unchecked Sendable {
  private let idGenerator: RuntimeTraceIDGenerator
  private let renderer: RuntimeTraceLineRenderer
  private let lineSink: @Sendable (String) -> Void
  /// When set, completed spans go here unrendered; the receiver sanitizes and encodes them off
  /// the caller's thread.
  private let recordSink: (@Sendable (RuntimeTraceSpanRecord) -> Void)?

  public init(
    idGenerator: RuntimeTraceIDGenerator = RuntimeTraceIDGenerator(),
    redactor: RuntimeTraceRedactor = RuntimeTraceRedactor(),
    encoder: RuntimeTraceNDJSONEncoder = RuntimeTraceNDJSONEncoder(),
    lineSink: @escaping @Sendable (String) -> Void
  ) {
    self.idGenerator = idGenerator
    self.renderer = RuntimeTraceLineRenderer(redactor: redactor, encoder: encoder)
    self.lineSink = lineSink
    self.recordSink = nil
  }

  public init(writer: RuntimeTraceFileWriter) {
    self.idGenerator = RuntimeTraceIDGenerator()
    self.renderer = RuntimeTraceLineRenderer()
    self.lineSink = writer.enqueue
    self.recordSink = writer.enqueue(record:)
  }

  public func startSpan(
    name: String,
    category: RuntimeTraceCategory,
    attributes: [String: RuntimeTraceAttributeValue] = [:],
    parent: RuntimeTraceContext? = nil,
    startedAt: Date = Date()
  ) -> RuntimeTraceSpan {
    let traceID = parent?.traceID ?? idGenerator.makeTraceID()
    let parentSpanID = parent?.spanID
    let context = RuntimeTraceContext(traceID: traceID, spanID: idGenerator.makeSpanID(), parentSpanID: parentSpanID)

    return RuntimeTraceSpan(
      recorder: self,
      context: context,
      name: name,
      category: category,
      startedAt: startedAt,
      attributes: attributes
    )
  }

  public func recordCompletedSpan(_ record: RuntimeTraceSpanRecord) {
    if let recordSink {
      recordSink(record)
    } else {
      lineSink(renderer.line(for: record))
    }
  }

  public func withSpan<Result>(
    name: String,
    category: RuntimeTraceCategory,
    attributes: [String: RuntimeTraceAttributeValue] = [:],
    parent: RuntimeTraceContext? = nil,
    startedAt: Date = Date(),
    _ operation: () throws -> Result
  ) throws -> Result {
    let span = startSpan(
      name: name,
      category: category,
      attributes: attributes,
      parent: parent,
      startedAt: startedAt
    )

    do {
      let result = try operation()
      span.finish(status: .succeeded)
      return result
    } catch let cancellation as CancellationError {
      span.cancel()
      throw cancellation
    } catch {
      span.fail(error: error)
      throw error
    }
  }

  public func withAsyncSpan<Result>(
    name: String,
    category: RuntimeTraceCategory,
    attributes: [String: RuntimeTraceAttributeValue] = [:],
    parent: RuntimeTraceContext? = nil,
    startedAt: Date = Date(),
    _ operation: () async throws -> Result
  ) async throws -> Result {
    let span = startSpan(
      name: name,
      category: category,
      attributes: attributes,
      parent: parent,
      startedAt: startedAt
    )

    do {
      let result = try await operation()
      span.finish(status: .succeeded)
      return result
    } catch let cancellation as CancellationError {
      span.cancel()
      throw cancellation
    } catch {
      span.fail(error: error)
      throw error
    }
  }

  internal func emit(_ line: String) {
    lineSink(line)
  }
}

public final class RuntimeTraceSpan: @unchecked Sendable {
  public let context: RuntimeTraceContext
  private let recorder: RuntimeTraceRecorder
  private let name: String
  private let category: RuntimeTraceCategory
  private let startedAt: Date

  private let lock = NSLock()
  private var isCompleted = false
  private var attributes: [String: RuntimeTraceAttributeValue]
  private var events: [RuntimeTraceEvent]

  fileprivate init(
    recorder: RuntimeTraceRecorder,
    context: RuntimeTraceContext,
    name: String,
    category: RuntimeTraceCategory,
    startedAt: Date,
    attributes: [String: RuntimeTraceAttributeValue]
  ) {
    self.recorder = recorder
    self.context = context
    self.name = name
    self.category = category
    self.startedAt = startedAt
    self.attributes = attributes
    self.events = []
  }

  public func addEvent(
    name: String,
    attributes: [String: RuntimeTraceAttributeValue] = [:],
    occurredAt: Date = Date()
  ) {
    lock.lock()
    guard !isCompleted else {
      lock.unlock()
      return
    }
    self.events.append(RuntimeTraceEvent(name: name, occurredAt: occurredAt, attributes: attributes))
    lock.unlock()
  }

  public func finish(
    status: RuntimeTraceStatus = .succeeded,
    attributes: [String: RuntimeTraceAttributeValue] = [:]
  ) {
    let record = complete(status: status, attributes: attributes, error: nil)
    record.map { recorder.recordCompletedSpan($0) }
  }

  public func fail(
    error: Error,
    attributes: [String: RuntimeTraceAttributeValue] = [:]
  ) {
    let summary = errorSummary(error)
    let traceError = RuntimeTraceError(summary: summary, detail: summary)
    let record = complete(status: .failed, attributes: attributes, error: traceError)
    record.map { recorder.recordCompletedSpan($0) }
  }

  public func cancel(
    attributes: [String: RuntimeTraceAttributeValue] = [:]
  ) {
    let record = complete(status: .cancelled, attributes: attributes, error: nil)
    record.map { recorder.recordCompletedSpan($0) }
  }

  private func complete(
    status: RuntimeTraceStatus,
    attributes additionalAttributes: [String: RuntimeTraceAttributeValue],
    error: RuntimeTraceError?
  ) -> RuntimeTraceSpanRecord? {
    lock.lock()
    defer { lock.unlock() }

    if isCompleted {
      return nil
    }

    isCompleted = true
    var finalAttributes = attributes
    for (key, value) in additionalAttributes {
      finalAttributes[key] = value
    }

    return RuntimeTraceSpanRecord(
      name: name,
      category: category,
      context: context,
      startedAt: startedAt,
      endedAt: Date(),
      status: status,
      attributes: finalAttributes,
      events: events,
      error: error
    )
  }

  private func errorSummary(_ error: Error) -> String {
    "\(type(of: error)).\(String(describing: error))"
  }
}

/// Turns a completed span into one NDJSON line. A record that cannot be made safe becomes a
/// static failure line that carries no span content.
public struct RuntimeTraceLineRenderer: Sendable {
  private let redactor: RuntimeTraceRedactor
  private let encoder: RuntimeTraceNDJSONEncoder

  public init(
    redactor: RuntimeTraceRedactor = RuntimeTraceRedactor(),
    encoder: RuntimeTraceNDJSONEncoder = RuntimeTraceNDJSONEncoder()
  ) {
    self.redactor = redactor
    self.encoder = encoder
  }

  public func line(for record: RuntimeTraceSpanRecord) -> String {
    guard isSafeToSerialize(record) else { return fallbackLine(for: record) }
    do {
      let sanitized = try redactor.sanitize(record)
      guard isSafeToSerialize(sanitized) else { return fallbackLine(for: sanitized) }
      do {
        return try encoder.encodeLine(sanitized)
      } catch {
        return fallbackLine(for: sanitized)
      }
    } catch {
      return fallbackLine(for: record)
    }
  }

  private func fallbackLine(for record: RuntimeTraceSpanRecord) -> String {
    var object: [String: Any] = [
      "name": "runtime_trace.record_failed",
      "category": RuntimeTraceCategory.diagnostics.rawValue,
      "traceId": record.context.traceID,
      "spanId": record.context.spanID,
      "status": RuntimeTraceStatus.failed.rawValue,
      "diagnostic.code": "runtime_trace.record_failed",
    ]

    if let parentSpanID = record.context.parentSpanID {
      object["parentSpanId"] = parentSpanID
    }

    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
      let fallback = String(data: data, encoding: .utf8)
    else {
      return "{\"status\":\"failed\"}"
    }

    return fallback
  }

  private func isSafeToSerialize(_ record: RuntimeTraceSpanRecord) -> Bool {
    !containsInvalidNumericValue(record.attributes)
      && !record.events.contains(where: { containsInvalidNumericValue($0.attributes) })
  }

  private func containsInvalidNumericValue(_ attributes: [String: RuntimeTraceAttributeValue]) -> Bool {
    attributes.values.contains { value in
      if case .number(let number) = value {
        return number.isNaN || number.isInfinite
      }
      return false
    }
  }
}
