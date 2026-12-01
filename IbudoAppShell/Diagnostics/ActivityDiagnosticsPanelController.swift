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
  public private(set) var revealedEventID: String?
  public private(set) var revealRequest = 0
  public private(set) var expandedEventIDs: Set<String> = []
  public private(set) var historyMessage: String?
  public var showsDiagnostics = false
  public private(set) var ownerHealth: DiagnosticsRead<OwnerActivityRecordingHealth> = .unknown
  public var showsOwnerHealth: Bool { readOwnerHealth != nil }
  private var isActive = true
  private var healthRevision = 0
  private let readOwnerHealth: (@MainActor () async throws -> OwnerActivityRecordingHealth)?
  private let observeEvents: @MainActor (Int, String?, @escaping @MainActor ([ActivityHistoryEntry]) -> Void) async throws -> Void
  private let recordEvents: @MainActor (String, Bool, Int, Int) -> Void
  private var scrolledRevealRequest: Int?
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
    observeEvents: @escaping @MainActor (Int, String?, @escaping @MainActor ([ActivityHistoryEntry]) -> Void) async throws -> Void = { _, _, receive in receive([]) },
    recordEvents: @escaping @MainActor (String, Bool, Int, Int) -> Void = { _, _, _, _ in },
    readOwnerHealth: (@MainActor () async throws -> OwnerActivityRecordingHealth)? = nil
  ) {
    self.observeEvents = observeEvents
    self.readOwnerHealth = readOwnerHealth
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

  public func revealEvent(id: String) {
    eventRevision += 1
    revealedEventID = id
    expandedEventIDs.insert(id)
    showsDiagnostics = false
    historyMessage = nil
    revealRequest += 1
    eventRequest += 1
    recordEvents("reveal", true, 0, 0)
  }

  public func consumeRevealScrollTarget() -> String? {
    guard scrolledRevealRequest != revealRequest,
      let id = revealedEventID, events.contains(where: { $0.id == id })
    else { return nil }
    scrolledRevealRequest = revealRequest
    return id
  }

  public func setEventExpanded(_ expanded: Bool, id: String) {
    if expanded { expandedEventIDs.insert(id) } else { expandedEventIDs.remove(id) }
  }

  public func copyRetainedRemotePath(eventID: String) {
    guard let path = events.first(where: { $0.id == eventID })?.retainedRemotePath else { return }
    let started = Date()
    let succeeded = copy(path)
    historyMessage = succeeded ? "Remote path copied." : "Could not copy remote path. Try again."
    recordEvents("copy_remote_path", succeeded, 1, Self.elapsed(started))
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
    guard isActive else { return }
    eventRevision += 1
    let request = eventRevision
    let started = Date()
    let limit = eventLimit
    let revealID = revealedEventID
    isReadingEvents = true
    eventsError = nil
    var received = false
    defer { if eventRevision == request { isReadingEvents = false } }
    do {
      try await observeEvents(limit + 1, revealID) { [weak self] entries in
        guard let self, self.eventRevision == request, !Task.isCancelled else { return }
        self.events = Array(entries.prefix(limit))
        if let revealID {
          if let revealed = entries.first(where: { $0.id == revealID }) {
            if !self.events.contains(where: { $0.id == revealID }) { self.events.append(revealed) }
          } else {
            self.historyMessage = "This activity event is no longer available."
          }
        }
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

  public func setActive(_ active: Bool, preservingSnapshot: Bool = false) {
    isActive = active
    if !active {
      deactivate()
      healthRevision += 1
      guard !preservingSnapshot else { return }
      ownerHealth = .unknown
      events = []
      eventsError = nil
      revealedEventID = nil
      expandedEventIDs = []
      hasOlderEvents = false
    }
  }

  func refreshOwnerHealth() async {
    guard isActive, let readOwnerHealth else { return }
    healthRevision += 1
    let request = healthRevision
    let result: DiagnosticsRead<OwnerActivityRecordingHealth>
    do { result = .available(try await readOwnerHealth()) }
    catch { result = .failed }
    guard request == healthRevision, !Task.isCancelled else { return }
    ownerHealth = result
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
