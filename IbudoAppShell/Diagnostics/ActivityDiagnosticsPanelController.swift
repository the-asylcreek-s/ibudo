import Foundation
import IbudoCommands
import IbudoCore
import Observation

@MainActor
@Observable
public final class ActivityDiagnosticsPanelController {
  public private(set) var snapshot: ActivityDiagnosticsSnapshot?
  public private(set) var isRefreshing = false
  public private(set) var message: String?
  public private(set) var events: [ActivityHistoryEntry] = []
  public private(set) var isReadingEvents = false
  public private(set) var eventsError: String?
  public private(set) var hasOlderEvents = false
  public private(set) var eventLimit = 100
  public private(set) var eventRequest = 0
  public var showsDiagnostics = false
  private let observeEvents: @MainActor (Int, @escaping @MainActor ([ActivityHistoryEntry]) -> Void) async throws -> Void
  private let recordEvents: @MainActor (String, Bool, Int, Int) -> Void
  private var eventRevision = 0
  private var revision = 0
  private let read: @MainActor () async throws -> ActivityDiagnosticsSnapshot
  private let copy: @MainActor (String) -> Bool
  private let recordOpen: @MainActor () -> Void
  private let recordRefresh: @MainActor (ActivityDiagnosticsSnapshot, Int) -> Void
  private let recordCopy: @MainActor (Bool, Int) -> Void

  public init(
    read: @escaping @MainActor () async throws -> ActivityDiagnosticsSnapshot = { throw CancellationError() },
    copy: @escaping @MainActor (String) -> Bool = { _ in false },
    recordOpen: @escaping @MainActor () -> Void = {},
    recordRefresh: @escaping @MainActor (ActivityDiagnosticsSnapshot, Int) -> Void = { _, _ in },
    recordCopy: @escaping @MainActor (Bool, Int) -> Void = { _, _ in },
    observeEvents: @escaping @MainActor (Int, @escaping @MainActor ([ActivityHistoryEntry]) -> Void) async throws -> Void = { _, receive in receive([]) },
    recordEvents: @escaping @MainActor (String, Bool, Int, Int) -> Void = { _, _, _, _ in }
  ) {
    self.observeEvents = observeEvents
    self.recordEvents = recordEvents
    self.read = read
    self.copy = copy
    self.recordOpen = recordOpen
    self.recordRefresh = recordRefresh
    self.recordCopy = recordCopy
  }

  public func openActivity() {
    showsDiagnostics = false
    eventLimit = 100
    eventRequest += 1
    recordEvents("open", true, 0, 0)
  }

  public func navigate(toDiagnostics: Bool) {
    showsDiagnostics = toDiagnostics
    recordEvents(toDiagnostics ? "diagnostics" : "history", true, events.count, 0)
  }

  public func refreshEvents(loadOlder: Bool = false) {
    if loadOlder { eventLimit += 100 }
    eventRequest += 1
    recordEvents(loadOlder ? "older" : "refresh", true, events.count, 0)
  }

  public func watchEvents() async {
    eventRevision += 1
    let request = eventRevision
    let started = Date()
    let limit = eventLimit
    isReadingEvents = true
    eventsError = nil
    var received = false
    defer { if eventRevision == request { isReadingEvents = false } }
    do {
      try await observeEvents(limit + 1) { [weak self] entries in
        guard let self, self.eventRevision == request, !Task.isCancelled else { return }
        self.events = Array(entries.prefix(limit))
        self.hasOlderEvents = entries.count > limit
        self.isReadingEvents = false
        self.eventsError = nil
        self.recordEvents(received ? "update" : "read", true, self.events.count, received ? 0 : Self.elapsed(started))
        received = true
      }
    } catch {
      guard eventRevision == request, !Task.isCancelled else { return }
      eventsError = events.isEmpty ? "Could not read activity. Retry to try again."
        : "Activity may be out of date. Retry to reconnect."
      recordEvents("read", false, events.count, Self.elapsed(started))
    }
  }

  public func activate() async {
    recordOpen()
    await refresh()
  }

  public func deactivate() {
    revision += 1
    eventRevision += 1
    isReadingEvents = false
    isRefreshing = false
  }

  public func refresh() async {
    revision += 1
    let request = revision
    let started = Date()
    isRefreshing = true
    message = nil
    defer { if revision == request { isRefreshing = false } }
    do {
      let result = try await read()
      guard revision == request, !Task.isCancelled else { return }
      snapshot = result
      recordRefresh(result, Self.elapsed(started))
    } catch {
      guard revision == request, !Task.isCancelled else { return }
      message = "Could not read diagnostics. Refresh to try again."
    }
  }

  public func copyReport() {
    guard let snapshot else { return }
    let started = Date()
    let succeeded = copy(ActivityDiagnosticsReportFormatter.format(snapshot))
    message = succeeded ? "Report copied." : "Could not copy report. Try again."
    recordCopy(succeeded, Self.elapsed(started))
  }

  private static func elapsed(_ started: Date) -> Int {
    Int(min(max(Date().timeIntervalSince(started) * 1_000, 0), 300_000))
  }
}
