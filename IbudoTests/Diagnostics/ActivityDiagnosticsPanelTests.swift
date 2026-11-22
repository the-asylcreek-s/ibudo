import Foundation
import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell
@testable import IbudoDiagnostics

@MainActor
final class ActivityDiagnosticsPanelTests: XCTestCase {
  private func snapshot(_ time: Double = 100) -> ActivityDiagnosticsSnapshot {
    ActivityDiagnosticsSnapshot(
      capturedAt: Date(timeIntervalSince1970: time),
      context: ActionContextDiagnosticsReport(context: .init()), database: .unknown,
      failures: .available([]), writer: nil, services: .init(), remoteLifecycle: [], restore: nil)
  }

  func testHistoryDoesNotReadDiagnosticsAndReopeningDefaultsToEvents() async {
    var diagnosticsReads = 0
    var requestedLimits: [Int] = []
    let value = snapshot()
    let entries = (0..<101).map { index in
      ActivityHistoryEntry(
        record: .init(
          draft: .init(
            id: "\(index)", category: .system,
            eventType: "test", severity: .info, status: .succeeded, summary: "Event \(index)")))
    }
    let controller = ActivityDiagnosticsPanelController(
      read: {
        diagnosticsReads += 1
        return value
      },
      observeEvents: { limit, _, receive in
        requestedLimits.append(limit)
        receive(entries)
      })
    controller.openActivity()
    await controller.watchEvents()
    XCTAssertEqual(diagnosticsReads, 0)
    XCTAssertEqual(controller.events.count, 100)
    XCTAssertTrue(controller.hasOlderEvents)
    controller.refreshEvents(loadOlder: true)
    await controller.watchEvents()
    XCTAssertEqual(requestedLimits, [101, 201])
    XCTAssertEqual(controller.events.count, 101)
    XCTAssertFalse(controller.hasOlderEvents)
    controller.navigate(toDiagnostics: true)
    await controller.activate()
    XCTAssertEqual(diagnosticsReads, 1)
    controller.deactivate()
    controller.openActivity()
    XCTAssertFalse(controller.showsDiagnostics)
    XCTAssertEqual(controller.eventLimit, 100)
  }

  func testRevealIncludesAndExpandsOlderEventAndCopiesExactMetadataPath() async {
    let path = "/tmp/ibudo-paste-20261009-120000-AbCd012345/image.png"
    let older = ActivityHistoryEntry(
      record: .init(
        draft: .init(
          id: "older", category: .ssh,
          eventType: "ssh.image_paste.failed", severity: .error, status: .failed,
          summary: "Image paste failed", message: "A display message is not a copy source",
          metadata: ["image_paste_remote_path": .string(path)])))
    let recent = (0..<101).map { index in
      ActivityHistoryEntry(
        record: .init(
          draft: .init(
            id: "recent-\(index)", category: .system,
            eventType: "test", severity: .info, status: .succeeded, summary: "Recent")))
    }
    var copied: [String] = []
    var requestedIDs: [String?] = []
    var copySucceeded = true
    let controller = ActivityDiagnosticsPanelController(
      copy: {
        copied.append($0)
        return copySucceeded
      },
      observeEvents: { _, id, receive in
        requestedIDs.append(id)
        receive(recent + (id == "older" ? [older] : []))
      })
    controller.navigate(toDiagnostics: true)
    controller.revealEvent(id: "older")
    controller.openActivity()
    await controller.watchEvents()
    XCTAssertEqual(requestedIDs, ["older"])
    XCTAssertFalse(controller.showsDiagnostics)
    XCTAssertTrue(controller.expandedEventIDs.contains("older"))
    XCTAssertEqual(controller.events.count, 101)
    XCTAssertEqual(controller.events.last, older)
    XCTAssertTrue(controller.hasOlderEvents)
    controller.copyRetainedRemotePath(eventID: "older")
    XCTAssertEqual(copied, [path])
    XCTAssertEqual(controller.historyMessage, "Remote path copied.")
    copySucceeded = false
    controller.copyRetainedRemotePath(eventID: "older")
    XCTAssertEqual(controller.historyMessage, "Could not copy remote path. Try again.")
    controller.copyRetainedRemotePath(eventID: "recent-0")
    XCTAssertEqual(copied.count, 2)
    controller.setEventExpanded(false, id: "older")
    XCTAssertFalse(controller.expandedEventIDs.contains("older"))
    let previousRequest = controller.revealRequest
    controller.revealEvent(id: "older")
    XCTAssertGreaterThan(controller.revealRequest, previousRequest)
    XCTAssertTrue(controller.expandedEventIDs.contains("older"))
  }

  func testRevealScrollConsumptionSurvivesHistoryRecreationAndAllowsExplicitRepeat() async {
    let entry = ActivityHistoryEntry(
      record: .init(
        draft: .init(
          id: "paste", category: .ssh,
          eventType: "ssh.image_paste.failed", severity: .error, status: .failed,
          summary: "Paste failed")))
    let controller = ActivityDiagnosticsPanelController(observeEvents: { _, _, receive in
      receive([entry])
    })
    controller.revealEvent(id: entry.id)
    XCTAssertNil(controller.consumeRevealScrollTarget(), "Wait until the requested row exists")
    await controller.watchEvents()
    XCTAssertEqual(
      ActivityHistoryView(controller: controller).controller.consumeRevealScrollTarget(), entry.id)
    controller.navigate(toDiagnostics: true)
    controller.navigate(toDiagnostics: false)
    let recreatedHistory = ActivityHistoryView(controller: controller)
    XCTAssertNil(recreatedHistory.controller.consumeRevealScrollTarget())
    await controller.watchEvents()
    XCTAssertNil(controller.consumeRevealScrollTarget(), "Live updates must not repeat the scroll")
    controller.revealEvent(id: entry.id)
    XCTAssertEqual(recreatedHistory.controller.consumeRevealScrollTarget(), entry.id)
    XCTAssertNil(controller.consumeRevealScrollTarget())
  }

  func testRevealOfPrunedEventReportsUnavailableWithoutSubstitutingAnotherEvent() async {
    let controller = ActivityDiagnosticsPanelController(observeEvents: { _, _, receive in
      receive([])
    })
    controller.revealEvent(id: "pruned")
    await controller.watchEvents()
    XCTAssertEqual(controller.revealedEventID, "pruned")
    XCTAssertTrue(controller.events.isEmpty)
    XCTAssertEqual(controller.historyMessage, "This activity event is no longer available.")
  }

  func testHistoryFailureKeepsPriorRowsAndRetryClearsStaleState() async {
    enum Failure: Error { case privateText }
    var fail = false
    let entry = ActivityHistoryEntry(
      record: .init(
        draft: .init(
          category: .git,
          eventType: "git.refresh", severity: .error, status: .failed, summary: "Git refresh failed"
        )))
    let controller = ActivityDiagnosticsPanelController(observeEvents: { _, _, receive in
      if fail { throw Failure.privateText }
      receive([entry])
    })
    await controller.watchEvents()
    fail = true
    await controller.watchEvents()
    XCTAssertEqual(controller.events, [entry])
    XCTAssertEqual(controller.eventsError, "Activity may be out of date. Retry to reconnect.")
    XCTAssertFalse(controller.isReadingEvents)
    fail = false
    await controller.watchEvents()
    XCTAssertNil(controller.eventsError)
    let empty = ActivityDiagnosticsPanelController(observeEvents: { _, _, _ in
      throw Failure.privateText
    })
    await empty.watchEvents()
    XCTAssertEqual(empty.eventsError, "Could not read activity. Retry to try again.")
  }

  func testHiddenHistoryDiscardsSuspendedUpdates() async {
    var receive: (@MainActor ([ActivityHistoryEntry]) -> Void)?
    var pending: CheckedContinuation<Void, Never>?
    let controller = ActivityDiagnosticsPanelController(observeEvents: { _, _, callback in
      receive = callback
      await withCheckedContinuation { pending = $0 }
    })
    let task = Task { await controller.watchEvents() }
    while pending == nil { await Task.yield() }
    XCTAssertTrue(controller.isReadingEvents)
    task.cancel()
    controller.deactivate()
    receive?([
      ActivityHistoryEntry(
        record: .init(
          draft: .init(
            category: .system,
            eventType: "hidden", severity: .info, status: .started, summary: "Hidden update")))
    ])
    pending?.resume()
    await task.value
    XCTAssertTrue(controller.events.isEmpty)
    XCTAssertFalse(controller.isReadingEvents)
  }

  func testOpenRefreshAndCopiesRecordExactlyOnceWithoutPolling() async {
    var reads = 0
    var opens = 0
    var refreshes = 0
    var copied: [String] = []
    var outcomes: [Bool] = []
    var copySucceeded = true
    let value = snapshot()
    let controller = ActivityDiagnosticsPanelController(
      read: {
        reads += 1
        return value
      },
      copy: {
        copied.append($0)
        return copySucceeded
      }, recordOpen: { opens += 1 },
      recordRefresh: { _, _ in refreshes += 1 },
      recordCopy: { result, _ in outcomes.append(result) })
    await controller.activate()
    XCTAssertEqual(opens, 1)
    XCTAssertEqual(reads, 1)
    await Task.yield()
    XCTAssertEqual(reads, 1)
    await controller.refresh()
    XCTAssertEqual(reads, 2)
    XCTAssertEqual(refreshes, 2)
    controller.copyReport()
    XCTAssertEqual(controller.message, "Report copied.")
    copySucceeded = false
    controller.copyReport()
    XCTAssertEqual(outcomes, [true, false])
    XCTAssertEqual(
      copied, Array(repeating: ActivityDiagnosticsReportFormatter.format(value), count: 2))
    XCTAssertEqual(controller.message, "Could not copy report. Try again.")
  }

  func testNewerReadWinsAndDisappearDiscardsSuspendedRead() async {
    var pending: [CheckedContinuation<ActivityDiagnosticsSnapshot, Error>] = []
    let controller = ActivityDiagnosticsPanelController(read: {
      try await withCheckedThrowingContinuation { pending.append($0) }
    })
    let old = Task { await controller.refresh() }
    while pending.count < 1 { await Task.yield() }
    let newer = Task { await controller.refresh() }
    while pending.count < 2 { await Task.yield() }
    pending[1].resume(returning: snapshot(200))
    await newer.value
    pending[0].resume(returning: snapshot(100))
    await old.value
    XCTAssertEqual(controller.snapshot?.capturedAt, Date(timeIntervalSince1970: 200))
    let hidden = Task { await controller.refresh() }
    while pending.count < 3 { await Task.yield() }
    controller.deactivate()
    pending[2].resume(returning: snapshot(300))
    await hidden.value
    XCTAssertEqual(controller.snapshot?.capturedAt, Date(timeIntervalSince1970: 200))
    XCTAssertFalse(controller.isRefreshing)
  }

  func testCancellationAndReadErrorDoNotExposeErrorText() async {
    enum Failure: Error { case privateSentinel }
    let controller = ActivityDiagnosticsPanelController(read: { throw Failure.privateSentinel })
    await controller.activate()
    XCTAssertNil(controller.snapshot)
    XCTAssertEqual(controller.message, "Could not read diagnostics. Refresh to try again.")
    var pending: CheckedContinuation<ActivityDiagnosticsSnapshot, Error>?
    let cancelled = ActivityDiagnosticsPanelController(read: {
      try await withCheckedThrowingContinuation { pending = $0 }
    })
    let task = Task { await cancelled.activate() }
    while pending == nil { await Task.yield() }
    task.cancel()
    pending?.resume(returning: snapshot())
    await task.value
    XCTAssertNil(cancelled.snapshot)
    XCTAssertFalse(cancelled.isRefreshing)
  }

  func testOwnerRecordingHealthIsSeparateFromClientWriterInCopiedReport() async {
    let base = snapshot()
    let health = OwnerActivityRecordingHealth(
      failureCount: 5, lastFailure: .storageUnavailable,
      pendingCount: 2, droppedCount: 3, traceFailureCount: 4)
    let writer = RuntimeTraceWriterHealth(
      writeState: .available, pendingLineCount: 0,
      flushScheduled: false, cumulativeDroppedLineCount: 0, lastFailure: nil)
    let report = ActivityDiagnosticsSnapshot(
      capturedAt: base.capturedAt, context: base.context,
      database: base.database, failures: base.failures, writer: writer, services: base.services,
      remoteLifecycle: [], restore: nil, ownerRecording: .available(health))
    var copied = ""
    let controller = ActivityDiagnosticsPanelController(
      read: { report },
      copy: {
        copied = $0
        return true
      })
    await controller.refresh()
    controller.copyReport()
    for line in [
      "Owner activity recording failures: 5", "Owner pending events: 2",
      "Owner dropped events: 3", "Owner historical recording failure: storage_unavailable",
      "Owner trace write failures: 4", "Trace writer current state: available",
    ] {
      XCTAssertTrue(copied.contains(line), line)
    }
    XCTAssertEqual(controller.snapshot?.ownerRecording, .available(health))
  }

  func testOwnerRecordingReadFailureIsDistinctFromUnknownAndHealthy() {
    let base = snapshot()
    XCTAssertTrue(
      ActivityDiagnosticsReportFormatter.format(base).contains("Owner recording: unknown"))
    let report = ActivityDiagnosticsSnapshot(
      capturedAt: base.capturedAt, context: base.context,
      database: base.database, failures: base.failures, writer: nil, services: base.services,
      remoteLifecycle: [], restore: nil, ownerRecording: .failed)
    let text = ActivityDiagnosticsReportFormatter.format(report)
    XCTAssertTrue(text.contains("Owner recording: read failed"))
    XCTAssertFalse(text.contains("Owner activity recording failures: 0"))
    XCTAssertTrue(text.contains("Trace writer: unknown"))
  }

  func testRecoveredWriterShowsCurrentAvailabilityAndHistoricalFailureSeparately() {
    let base = snapshot()
    let writer = RuntimeTraceWriterHealth(
      writeState: .available, pendingLineCount: 0,
      flushScheduled: false, cumulativeDroppedLineCount: 3, lastFailure: .write)
    let report = ActivityDiagnosticsSnapshot(
      capturedAt: base.capturedAt, context: base.context,
      database: .unknown, failures: .available([]), writer: writer, services: .init(),
      remoteLifecycle: [], restore: nil)
    let text = ActivityDiagnosticsReportFormatter.format(report)
    XCTAssertTrue(text.contains("Trace writer current state: available"))
    XCTAssertTrue(text.contains("Historical writer failure: write"))
    XCTAssertTrue(text.contains("Cumulative dropped lines: 3"))
    XCTAssertFalse(text.contains("Trace writer current state: failed"))
  }

  func testLifecycleReportIsBoundedAndOmitsRequestIdentity() {
    var history = RemoteToolDiagnosticHistory()
    for index in 0..<120 {
      history.append(
        .init(
          operation: .invalidate, result: .invalidated, reason: .transportLost,
          count: index, durationMilliseconds: 400_000, requestID: "PRIVATE_SENTINEL"),
        now: Date(timeIntervalSince1970: Double(index)), activeConnectionGenerationCount: 2)
    }
    let base = snapshot()
    let report = ActivityDiagnosticsSnapshot(
      capturedAt: base.capturedAt, context: base.context,
      database: .unknown, failures: .available([]), writer: nil, services: .init(),
      remoteLifecycle: history.entries,
      restore: .init(
        mode: .restored, workspaceCount: 1,
        tabCount: 2, terminalCount: 3, sshTerminalCount: 1, warningCount: 1,
        warnings: [.missingSSHTerminalContext], sshPanesWithLiveIdentity: 0,
        sshPanesWithRegistrations: 0))
    let text = ActivityDiagnosticsReportFormatter.format(report)
    let lifecycle = ActivityDiagnosticsReportFormatter.sections(report).last!
    XCTAssertEqual(lifecycle.lines.count, 100)
    XCTAssertFalse(text.contains("PRIVATE_SENTINEL"))
    XCTAssertTrue(text.contains("reason=transport_lost"))
    XCTAssertTrue(text.contains("duration_ms=300000"))
    XCTAssertTrue(text.contains("active_generations=2"))
    XCTAssertTrue(text.contains("Restored SSH panes with live identity: 0"))
    XCTAssertTrue(text.contains("missing_ssh_terminal_context"))
    XCTAssertLessThan(text.count, 40_000)
  }

  func testReportUsesSafeSectionsAndDistinguishesUnknownEmptyAndFailure() {
    let report = snapshot()
    let text = ActivityDiagnosticsReportFormatter.format(report)
    XCTAssertEqual(text, ActivityDiagnosticsReportFormatter.format(report))
    for expected in [
      "Context and terminal", "terminal: unavailable", "Database: unknown",
      "No recent failures.", "Trace writer: unknown", "Ports: unknown", "Restore: unknown",
      "No remote lifecycle evidence recorded.",
    ] {
      XCTAssertTrue(text.contains(expected), expected)
    }
    let database = DatabaseDiagnosticsReport(
      schemaVersion: 4, appliedMigrationVersions: [1, 2],
      pendingMigrationVersions: [], rowCounts: ["PRIVATE_SENTINEL": 123, "activity_events": 4],
      recoveryState: .opened)
    let populated = ActivityDiagnosticsSnapshot(
      capturedAt: report.capturedAt, context: report.context,
      database: .available(database), failures: .failed, writer: nil, services: .init(),
      remoteLifecycle: [], restore: nil)
    let output = ActivityDiagnosticsReportFormatter.format(populated)
    XCTAssertFalse(output.contains("PRIVATE_SENTINEL"))
    XCTAssertTrue(output.contains("activity_events: 4 rows"))
    XCTAssertTrue(output.contains("Pending migrations: none"))
    XCTAssertTrue(output.contains("Recent failures: read failed"))
  }
}
