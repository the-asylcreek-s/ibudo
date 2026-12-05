import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoTerminalRuntime

/// Records a file download in Activity like `UploadActivityOwner` records a copy: same category
/// and event family, progress submitted at most once a second.
@MainActor
final class DownloadActivityOwner {
  static let eventType = "ssh.file_download"
  private struct Attempt {
    let span: RuntimeTraceSpan
    let name: String
    let startedAt: TimeInterval
    var lastProgress: TimeInterval
  }
  private let store: any ActivityEventSink
  private let trace: RuntimeTraceRecorder
  private let now: () -> TimeInterval
  private var attempts: [UUID: Attempt] = [:]

  init(
    store: any ActivityEventSink, trace: RuntimeTraceRecorder,
    now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
  ) {
    self.store = store
    self.trace = trace
    self.now = now
  }

  func start(id: UUID, name: String, source: String, context: ActivityEventContext) {
    let span = trace.startSpan(
      name: "ssh.file_download", category: .externalOperation,
      attributes: ["attempt_id": .string(id.uuidString)])
    attempts[id] = Attempt(span: span, name: name, startedAt: now(), lastProgress: -1)
    submit {
      try store.submit(
        ActivityEventDraft(
          id: id.uuidString, category: .ssh, eventType: Self.eventType, severity: .info,
          status: .started, summary: "Downloading file: \(name)", context: context,
          metadata: ["download_source": .string(redacted(source))],
          traceID: span.context.traceID, spanID: span.context.spanID))
    }
  }

  func progress(id: UUID, bytes: Int64, expected: Int64) {
    guard var attempt = attempts[id] else { return }
    let elapsed = now() - attempt.startedAt
    guard elapsed - attempt.lastProgress >= 1 else { return }
    attempt.lastProgress = elapsed
    attempts[id] = attempt
    report(id, attempt, status: .started, severity: .info, summary: "Downloading file: \(attempt.name)",
      metadata: ["download_bytes": .number(Double(bytes)), "download_expected_bytes": .number(Double(expected))])
  }

  func finish(id: UUID, saved: SSHFileUploadResult) {
    guard let attempt = attempts.removeValue(forKey: id) else { return }
    report(id, attempt, status: .succeeded, severity: .info, summary: "File downloaded: \(saved.basename)",
      metadata: ["download_bytes": .number(Double(saved.bytes)), "download_path": .string(redacted(saved.path))])
    attempt.span.finish(status: .succeeded)
  }

  func fail(id: UUID, code: String, message: String) {
    guard let attempt = attempts.removeValue(forKey: id) else { return }
    report(id, attempt, status: .failed, severity: .error, summary: "File download failed: \(attempt.name)",
      code: "file_download_\(code)", message: message)
    attempt.span.finish(status: .failed)
  }

  private func report(
    _ id: UUID, _ attempt: Attempt, status: ActivityEventStatus, severity: ActivityEventSeverity,
    summary: String, code: String? = nil, message: String? = nil,
    metadata: [String: ActivityMetadataValue] = [:]
  ) {
    submit {
      try store.submitReclassification(
        ActivityEventReclassification(
          eventID: id.uuidString, expectedCategory: .ssh, eventType: Self.eventType,
          severity: severity, status: status, summary: summary, diagnosticCode: code,
          metadata: metadata, message: message,
          durationMS: Int(max(0, now() - attempt.startedAt) * 1_000)))
    }
  }

  private func submit(_ write: () throws -> Void) {
    do { try write() } catch {
      trace.startSpan(name: "ssh.file_download.activity_write_failed", category: .storage)
        .finish(status: .failed)
    }
  }

  private func redacted(_ value: String) -> String {
    SensitiveDataRedaction().sanitizeNotificationText(value, maxLength: 2_000)
  }
}
