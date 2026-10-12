import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

@MainActor
final class ActivityDiagnosticsOwner {
  typealias DatabaseRead = @MainActor () async throws -> DatabaseDiagnosticsReport?
  typealias FailureRead = @MainActor () async throws -> [FailedActivityDiagnosticsReport]
  private let context: @MainActor (Date) -> ActionContextDiagnosticsReport
  private let services: @MainActor () async -> ActivityDiagnosticsServices
  private let history: @MainActor () -> [RemoteToolDiagnosticHistory.Entry]
  private let readDatabase: DatabaseRead
  private let readFailures: FailureRead
  private let writer: @MainActor () -> RuntimeTraceWriterHealth?
  private let trace: RuntimeTraceRecorder
  private let appendActivity: @MainActor (ActivityEventDraft) -> Void
  private var reportedReadFailures: Set<ActivityDiagnosticsFailure> = []
  private var reportedHistoryReadFailure = false
  var restore: ActivityDiagnosticsRestore?

  init(context: @escaping @MainActor (Date) -> ActionContextDiagnosticsReport,
       services: @escaping @MainActor () async -> ActivityDiagnosticsServices,
       history: @escaping @MainActor () -> [RemoteToolDiagnosticHistory.Entry],
       readDatabase: @escaping DatabaseRead, readFailures: @escaping FailureRead,
       writer: @escaping @MainActor () -> RuntimeTraceWriterHealth?,
       trace: RuntimeTraceRecorder,
       appendActivity: @escaping @MainActor (ActivityEventDraft) -> Void) {
    self.context = context
    self.services = services
    self.history = history
    self.readDatabase = readDatabase
    self.readFailures = readFailures
    self.writer = writer
    self.trace = trace
    self.appendActivity = appendActivity
  }

  func read() async -> ActivityDiagnosticsSnapshot {
    let now = Date()
    let context = context(now)
    let history = history()
    let writer = writer()
    let services = await services()
    let database: DiagnosticsRead<DatabaseDiagnosticsReport>
    let failures: DiagnosticsRead<[FailedActivityDiagnosticsReport]>
    do {
      database = try await readDatabase().map { .available($0) } ?? .unknown
    } catch { database = .failed }
    do { failures = .available(Array(try await readFailures().prefix(50))) }
    catch { failures = .failed }
    return ActivityDiagnosticsSnapshot(capturedAt: now, context: context, database: database,
      failures: failures, writer: writer, services: services, remoteLifecycle: history, restore: restore)
  }

  func recordHistory(action: String, succeeded: Bool, count: Int, durationMilliseconds: Int) {
    let span = trace.startSpan(name: "activity.history.\(action)", category: .diagnostics,
      attributes: ["activity.outcome": .string(succeeded ? "succeeded" : "failed"),
                   "activity.count": .number(Double(count)),
                   "duration_ms": .number(Double(durationMilliseconds))])
    span.finish(status: succeeded ? .succeeded : .failed)
    guard action == "read", !succeeded, !reportedHistoryReadFailure else { return }
    reportedHistoryReadFailure = true
    appendActivity(ActivityEventDraft(category: .storage, eventType: "activity.history.read_failed",
      severity: .error, status: .failed, summary: "Activity history could not be read.",
      message: "Retry from the Activity sidebar.", diagnosticCode: "activity_history_read_failed",
      recovery: .retryable, traceID: span.context.traceID, spanID: span.context.spanID))
  }

  func recordOpen() { record(action: "open", succeeded: true, durationMilliseconds: 0) }

  func recordRefresh(snapshot: ActivityDiagnosticsSnapshot, durationMilliseconds: Int) {
    let databaseFailed = snapshot.database == .failed
    let failuresFailed = snapshot.failures == .failed
    record(action: "refresh", succeeded: !databaseFailed && !failuresFailed,
           durationMilliseconds: durationMilliseconds, evidenceCount: snapshot.remoteLifecycle.count)
    // Once per owner lifetime: querying the failed-activity report must not feed itself indefinitely.
    if databaseFailed { recordReadFailureOnce(.databaseRead) }
    if failuresFailed { recordReadFailureOnce(.failureRead) }
  }

  func recordCopy(succeeded: Bool, durationMilliseconds: Int = 0) {
    record(action: "copy", succeeded: succeeded, durationMilliseconds: durationMilliseconds,
           activity: true, failure: succeeded ? nil : .copy)
  }

  private func recordReadFailureOnce(_ failure: ActivityDiagnosticsFailure) {
    guard reportedReadFailures.insert(failure).inserted else { return }
    record(action: "read_failure", succeeded: false, durationMilliseconds: 0,
           activity: true, failure: failure)
  }

  private func record(action: String, succeeded: Bool, durationMilliseconds: Int,
                      activity: Bool = false, evidenceCount: Int = 0, failure: ActivityDiagnosticsFailure? = nil) {
    let span = trace.startSpan(name: "activity.diagnostics.\(action)", category: .diagnostics,
      attributes: ["diagnostics.outcome": .string(succeeded ? "succeeded" : "failed"),
                   "duration_ms": .number(Double(min(max(durationMilliseconds, 0), 300_000))),
                   "diagnostics.evidence_count": .number(Double(min(max(evidenceCount, 0), 100)))])
    span.finish(status: succeeded ? .succeeded : .failed)
    guard activity else { return }
    appendActivity(ActivityEventDraft(category: .system, eventType: "activity.diagnostics.\(action)",
      severity: succeeded ? .info : .error, status: succeeded ? .succeeded : .failed,
      summary: succeeded ? "Diagnostics copied" : "Diagnostics operation failed",
      diagnosticCode: failure?.rawValue, traceID: span.context.traceID, spanID: span.context.spanID))
  }
}
