import Foundation

/// A moment worth a desktop banner: a pane just started needing the user or just finished.
public struct PaneAlert: Sendable, Equatable {
  public enum Kind: Sendable, Equatable {
    case blocked, done, failed

    fileprivate var rank: Int {
      switch self {
      case .blocked: 2
      case .failed: 1
      case .done: 0
      }
    }
  }

  public enum Source: Sendable, Equatable {
    case record, notification
  }

  public var paneID: PaneContentID
  public var kind: Kind
  public var source: Source
  /// The record's app, or a notification row's title.
  public var app: String?
  public var blockedKind: ProgramStatusRecord.BlockedKind?
  public var message: String?
  public var updatedAt: Int64

  public init(
    paneID: PaneContentID, kind: Kind, source: Source, app: String? = nil,
    blockedKind: ProgramStatusRecord.BlockedKind? = nil, message: String? = nil, updatedAt: Int64
  ) {
    self.paneID = paneID
    self.kind = kind
    self.source = source
    self.app = app
    self.blockedKind = blockedKind
    self.message = message
    self.updatedAt = updatedAt
  }

  /// Blocked beats failed beats done; a record beats a notification row; then the newer one wins.
  func outranks(_ other: PaneAlert) -> Bool {
    (kind.rank, source == .record ? 1 : 0, updatedAt)
      > (other.kind.rank, other.source == .record ? 1 : 0, other.updatedAt)
  }
}

/// Turns the server's metadata and notification rows into alerts. The first snapshot only sets the
/// baseline, so a launch or reconnect never replays what was already there. A replacement
/// coordinator takes a copy so the hand-over stays quiet too.
public struct PaneAlertDetector: Sendable {
  public struct NotificationRow: Sendable, Equatable {
    public var id: String
    public var paneID: PaneContentID
    public var title: String
    public var body: String
    public var deliveredAt: Date

    public init(id: String, paneID: PaneContentID, title: String, body: String, deliveredAt: Date) {
      self.id = id
      self.paneID = paneID
      self.title = title
      self.body = body
      self.deliveredAt = deliveredAt
    }
  }

  /// Newest `updatedAt` seen per pane, working ticks included. Nil until the first snapshot.
  private var newest: [PaneContentID: Int64]?
  /// Ids of unread rows already seen. Nil until the first history.
  private var knownUnread: Set<String>?

  public init() {}

  /// Records newer than anything seen for their pane that need the user or have finished raise
  /// one alert per pane. Working ticks and records that did not change raise nothing.
  public mutating func ingest(programStatus: [String: [ProgramStatusRecord]]) -> [PaneAlert] {
    let previous = newest
    var updated = previous ?? [:]
    var alerts: [PaneAlert] = []
    for (id, records) in programStatus {
      let paneID = PaneContentID(id)
      guard let latest = records.map(\.updatedAt).max() else { continue }
      let seen = updated[paneID] ?? .min
      updated[paneID] = max(seen, latest)
      guard previous != nil,
        let record = records.filter({ $0.updatedAt > seen }).filter({ Self.kind(of: $0) != nil })
          .max(by: { $0.updatedAt < $1.updatedAt }),
        let kind = Self.kind(of: record)
      else { continue }
      alerts.append(
        PaneAlert(
          paneID: paneID, kind: kind, source: .record, app: record.app,
          blockedKind: kind == .blocked ? record.kind : nil,
          message: record.message ?? record.title, updatedAt: record.updatedAt))
    }
    newest = updated
    return alerts
  }

  /// `rows` are the unread notification rows. Only ids not seen before raise an alert.
  public mutating func ingest(unreadNotifications rows: [NotificationRow]) -> [PaneAlert] {
    let previous = knownUnread
    knownUnread = Set(rows.map(\.id))
    guard let previous else { return [] }
    return rows.filter { !previous.contains($0.id) }.map {
      PaneAlert(
        paneID: $0.paneID, kind: .blocked, source: .notification, app: $0.title,
        message: $0.body.isEmpty ? nil : $0.body,
        updatedAt: Int64($0.deliveredAt.timeIntervalSince1970 * 1000))
    }
  }

  private static func kind(of record: ProgramStatusRecord) -> PaneAlert.Kind? {
    switch record.state {
    case .blocked: .blocked
    case .done: .done
    case .error: .failed
    case .idle, .working: nil
    }
  }
}

/// Holds each pane's alert briefly so one event reported twice (Claude sends OSC 9 and a blocked
/// record) makes one banner, and keeps a busy pane to one banner per `minimumInterval`.
public struct PaneAlertScheduler: Sendable {
  public static let coalesceWindow: TimeInterval = 2
  public static let minimumInterval: TimeInterval = 30

  private struct Pending {
    var alert: PaneAlert
    var submittedAt: Date
    var readyAt: Date
  }

  private var pending: [PaneContentID: Pending] = [:]
  private var lastPosted: [PaneContentID: Date] = [:]

  public init() {}

  /// The earliest moment `flush` has something to post.
  public var nextReadyAt: Date? { pending.values.map(\.readyAt).min() }

  public mutating func submit(_ alert: PaneAlert, now: Date) {
    if var held = pending[alert.paneID] {
      // Within the window both describe one event, so the stronger wins. Later, while the pane
      // waits out its quiet interval, the newer one is the pane's current state.
      let sameEvent = now <= held.submittedAt.addingTimeInterval(Self.coalesceWindow)
      if sameEvent ? alert.outranks(held.alert) : alert.updatedAt > held.alert.updatedAt {
        held.alert = alert
        pending[alert.paneID] = held
      }
      return
    }
    let readyAt = max(
      now.addingTimeInterval(Self.coalesceWindow),
      lastPosted[alert.paneID].map { $0.addingTimeInterval(Self.minimumInterval) } ?? .distantPast)
    pending[alert.paneID] = Pending(alert: alert, submittedAt: now, readyAt: readyAt)
  }

  /// Removes every alert that is ready. Those `shouldPost` refuses are dropped, and only the
  /// posted ones start a pane's quiet interval.
  public mutating func flush(now: Date, shouldPost: (PaneAlert) -> Bool) -> [PaneAlert] {
    var ready: [PaneAlert] = []
    for (paneID, held) in pending where held.readyAt <= now {
      pending[paneID] = nil
      guard shouldPost(held.alert) else { continue }
      lastPosted[paneID] = now
      ready.append(held.alert)
    }
    lastPosted = lastPosted.filter { now < $0.value.addingTimeInterval(Self.minimumInterval) }
    return ready.sorted { $0.updatedAt < $1.updatedAt }
  }
}

/// What a banner says.
public enum PaneAlertContent {
  public static let maxLength = 200

  public static func make(
    _ alert: PaneAlert, location: PaneAttentionLocation
  ) -> (title: String, subtitle: String, body: String) {
    let redaction = SensitiveDataRedaction()
    func clean(_ text: String?) -> String {
      redaction.sanitizeNotificationText(text ?? "", maxLength: maxLength)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let app = clean(alert.app)
    let title: String
    switch alert.source {
    case .notification:
      title = app.isEmpty ? "Terminal notification" : app
    case .record:
      let name = app.isEmpty ? "A program" : app
      switch alert.kind {
      case .blocked:
        switch alert.blockedKind {
        case .permission?: title = "\(name) needs permission"
        case .question?: title = "\(name) has a question"
        case .auth?: title = "\(name) needs you to sign in"
        case nil: title = "\(name) needs you"
        }
      case .done: title = "\(name) finished"
      case .failed: title = "\(name) failed"
      }
    }
    let message = clean(alert.message)
    return (title, location.path, message.isEmpty ? title : message)
  }
}
