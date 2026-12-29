import Foundation

/// One OSC 7501 record, as the owner's server publishes it.
public struct ProgramStatusRecord: Decodable, Equatable, Sendable {
  public enum State: String, Decodable, Sendable {
    case idle, working, done, blocked, error
  }

  public enum BlockedKind: String, Decodable, Sendable {
    case permission, question, auth
  }

  public var id: String
  public var state: State
  public var kind: BlockedKind?
  /// 0...100. Absent means indeterminate.
  public var progress: Int?
  public var app: String?
  public var title: String?
  public var message: String?
  /// Unix milliseconds. Strictly increasing per pane, so an acknowledgement through one record
  /// never covers a later one.
  public var updatedAt: Int64

  public init(
    id: String = "", state: State, kind: BlockedKind? = nil, progress: Int? = nil,
    app: String? = nil, title: String? = nil, message: String? = nil, updatedAt: Int64
  ) {
    self.id = id
    self.state = state
    self.kind = kind
    self.progress = progress
    self.app = app
    self.title = title
    self.message = message
    self.updatedAt = updatedAt
  }

  /// Done and error records stay until the user has seen them.
  public var isFinished: Bool { state == .done || state == .error }
}

/// An unread desktop notification, shown as "needs you" until the user has seen it.
public struct PaneNotificationAttention: Sendable, Equatable {
  public var id: String
  public var title: String
  public var body: String
  public var deliveredAt: Date

  public init(id: String, title: String, body: String, deliveredAt: Date) {
    self.id = id
    self.title = title
    self.body = body
    self.deliveredAt = deliveredAt
  }

  var updatedAt: Int64 { Int64(deliveredAt.timeIntervalSince1970 * 1000) }
}

/// Everything that can say something about a pane. The tab glyph, the bar and the inbox derive from it.
public struct PaneStatusSources: Sendable, Equatable {
  /// OSC 9;4. It expires on its own and has no acknowledgement.
  public var progress: PaneStatus = .none
  public var records: [ProgramStatusRecord] = []
  public var notification: PaneNotificationAttention?
  /// Percent (0...100) of a paste upload in flight. Its ring and bar rank below the other sources'.
  public var upload: Int?

  public init(
    progress: PaneStatus = .none, records: [ProgramStatusRecord] = [],
    notification: PaneNotificationAttention? = nil, upload: Int? = nil
  ) {
    self.progress = progress
    self.records = records
    self.notification = notification
    self.upload = upload
  }

  public var isEmpty: Bool {
    progress == .none && records.isEmpty && notification == nil && upload == nil
  }
}

extension PaneStatusIndicator {
  /// Higher wins when several sources speak for one pane.
  var rank: Int {
    switch self {
    case .needsYou: 4
    case .failed: 3
    case .done: 2
    case .ring: 1
    case .spinner: 0
    }
  }

  static func top(of indicators: [PaneStatusIndicator?]) -> PaneStatusIndicator? {
    var best: PaneStatusIndicator?
    for case let indicator? in indicators where indicator.rank > (best?.rank ?? -1) {
      best = indicator
    }
    return best
  }
}

extension PaneStatus {
  /// The newest record wins a tie, and its ring beats the 9;4 one so the glyph and the bar agree.
  public init(sources: PaneStatusSources) {
    let records = sources.records.sorted { $0.updatedAt > $1.updatedAt }
    var indicators = records.map { record -> PaneStatusIndicator? in
      switch record.state {
      case .idle: nil
      case .blocked: .needsYou
      case .error: .failed
      case .done: .done
      case .working: record.progress.map { .ring(percent: $0, tone: .accent) } ?? .spinner
      }
    }
    indicators.append(sources.progress.indicator)
    indicators.append(sources.upload.map { .ring(percent: $0, tone: .accent) })
    if sources.notification != nil { indicators.append(.needsYou) }
    let working = records.first { $0.state == .working && $0.progress != nil }
    self.init(
      indicator: PaneStatusIndicator.top(of: indicators),
      bar: working?.progress.map { PaneProgressBar(percent: $0, tone: .accent) }
        ?? sources.progress.bar
        ?? sources.upload.map { PaneProgressBar(percent: $0, tone: .accent) })
  }
}

public enum PaneAttentionLevel: Sendable, Equatable {
  public enum Outcome: Sendable, Equatable {
    case done, failed
  }

  case needsYou
  case finished(Outcome)
  case working

  var rank: Int {
    switch self {
    case .needsYou: 3
    case .finished(.failed): 2
    case .finished(.done): 1
    case .working: 0
    }
  }
}

/// What one pane asks of the user, taken from its top-ranked source. OSC 9;4 contributes none:
/// it expires after seconds and cannot be acknowledged, so it only drives the glyph and the bar.
public struct PaneAttentionItem: Sendable, Equatable {
  /// Nil for a notice that belongs to no pane.
  public var paneID: PaneContentID?
  public var level: PaneAttentionLevel
  public var app: String?
  public var message: String?
  public var updatedAt: Int64
  /// For a finished record: what to acknowledge so the server drops it. Nil otherwise.
  public var ackThrough: Int64?
  /// Set for ibùdó's own notice, which sits beside whatever else its pane reports.
  public var noticeID: String?
  /// What a notice's row names when it has no pane.
  public var place: String?

  public var id: String { noticeID ?? paneID?.rawValue ?? "" }

  public init(
    paneID: PaneContentID? = nil, level: PaneAttentionLevel, app: String? = nil,
    message: String? = nil, updatedAt: Int64, ackThrough: Int64? = nil, noticeID: String? = nil,
    place: String? = nil
  ) {
    self.paneID = paneID
    self.level = level
    self.app = app
    self.message = message
    self.updatedAt = updatedAt
    self.ackThrough = ackThrough
    self.noticeID = noticeID
    self.place = place
  }

  /// Nil when nothing in `sources` needs attention or reports work.
  public init?(paneID: PaneContentID, sources: PaneStatusSources) {
    var candidates: [PaneAttentionItem] = sources.records.compactMap { record in
      let level: PaneAttentionLevel
      switch record.state {
      case .idle: return nil
      case .blocked: level = .needsYou
      case .error: level = .finished(.failed)
      case .done: level = .finished(.done)
      case .working: level = .working
      }
      return PaneAttentionItem(
        paneID: paneID, level: level, app: record.app, message: record.message ?? record.title,
        updatedAt: record.updatedAt, ackThrough: record.isFinished ? record.updatedAt : nil)
    }
    if let notification = sources.notification {
      candidates.append(
        PaneAttentionItem(
          paneID: paneID, level: .needsYou, app: notification.title,
          message: notification.body.isEmpty ? nil : notification.body,
          updatedAt: notification.updatedAt))
    }
    let best = candidates.max {
      ($0.level.rank, $0.updatedAt) < ($1.level.rank, $1.updatedAt)
    }
    guard let best else { return nil }
    self = best
  }
}

/// Where a pane lives, for the row that names it. Injected so the inbox stays pure.
public struct PaneAttentionLocation: Sendable, Equatable {
  public var machine: String?
  public var workspaceName: String
  public var tabTitle: String
  public var paneTitle: String

  public init(machine: String? = nil, workspaceName: String, tabTitle: String, paneTitle: String) {
    self.machine = machine
    self.workspaceName = workspaceName
    self.tabTitle = tabTitle
    self.paneTitle = paneTitle
  }
}

extension PaneAttentionLocation {
  /// `machine › workspace › tab › pane`. A pane named like its tab adds nothing, so it is left out.
  public var path: String {
    [machine, workspaceName, tabTitle, paneTitle == tabTitle ? nil : paneTitle]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " › ")
  }
}

extension PaneAttentionLevel {
  /// The glyph a tab and a row draw for this level.
  public var indicator: PaneStatusIndicator {
    switch self {
    case .needsYou: .needsYou
    case .finished(.done): .done
    case .finished(.failed): .failed
    case .working: .spinner
    }
  }
}

extension PaneAttentionItem {
  /// "now", "4m", "2h", "3d": how long ago the pane last reported.
  public func ageLabel(now: Date) -> String {
    let seconds = Int(now.timeIntervalSince1970) - Int(updatedAt / 1000)
    switch seconds {
    case ..<60: return "now"
    case ..<3600: return "\(seconds / 60)m"
    case ..<86_400: return "\(seconds / 3600)h"
    default: return "\(seconds / 86_400)d"
    }
  }
}

/// The attention items grouped for display, newest first within a section.
public struct PaneAttentionInbox: Sendable, Equatable {
  public struct Row: Sendable, Equatable {
    public var item: PaneAttentionItem
    public var location: PaneAttentionLocation

    public init(item: PaneAttentionItem, location: PaneAttentionLocation) {
      self.item = item
      self.location = location
    }
  }

  public private(set) var needsYou: [Row] = []
  public private(set) var finished: [Row] = []
  public private(set) var working: [Row] = []

  /// What the bell counts: panes that need the user or have finished.
  public var count: Int { needsYou.count + finished.count }
  public var needsYouCount: Int { needsYou.count }
  public var keepsBellBright: Bool {
    !needsYou.isEmpty || finished.contains { $0.item.level == .finished(.failed) }
  }
  /// True when no pane needs the user, has finished or is working.
  public var isEmpty: Bool { needsYou.isEmpty && finished.isEmpty && working.isEmpty }

  /// The panes besides `current` that need the user or have finished, in the bell's order. ibùdó's
  /// own notices are left out: going to their pane does not clear them.
  public func waiting(besides current: PaneContentID?) -> [PaneAttentionItem] {
    (needsYou + finished).map(\.item).filter {
      $0.noticeID == nil && $0.paneID != nil && $0.paneID != current
    }
  }

  /// Items whose pane `locate` cannot find are dropped: the pane is gone. A notice outlives it.
  public init(items: [PaneAttentionItem], locate: (PaneContentID) -> PaneAttentionLocation?) {
    let rows = items.compactMap { item -> Row? in
      if let location = item.paneID.flatMap(locate) { return Row(item: item, location: location) }
      guard item.noticeID != nil else { return nil }
      let place = PaneAttentionLocation(
        workspaceName: item.place ?? "", tabTitle: "", paneTitle: "")
      return Row(item: item, location: place)
    }.sorted { $0.item.updatedAt > $1.item.updatedAt }
    for row in rows {
      switch row.item.level {
      case .needsYou: needsYou.append(row)
      case .finished: finished.append(row)
      case .working: working.append(row)
      }
    }
  }
}

/// What a workspace row shows: its most urgent pane glyph and how many panes need the user.
public struct WorkspaceAttentionSummary: Sendable, Equatable {
  public var top: PaneStatusIndicator?
  public var needsYou: Int

  public init(top: PaneStatusIndicator? = nil, needsYou: Int = 0) {
    self.top = top
    self.needsYou = needsYou
  }

  public init(statuses: [PaneStatus], items: [PaneAttentionItem]) {
    self.init(
      top: PaneStatusIndicator.top(of: statuses.map(\.indicator)),
      needsYou: items.filter { $0.level == .needsYou }.count)
  }
}

/// Goes through the waiting panes one at a time and starts over once all were shown. A finished pane
/// leaves the bell when it is seen, so the pane on screen alone cannot tell how far this has come.
public struct PaneAttentionWalk: Sendable {
  /// The update each pane was shown for: one that reports again counts as new.
  private var shown: [PaneContentID: Int64] = [:]

  public init() {}

  public mutating func next(
    in inbox: PaneAttentionInbox, from current: PaneContentID?
  ) -> PaneContentID? {
    for item in inbox.waiting(besides: nil) where item.paneID == current { show(item) }
    let waiting = inbox.waiting(besides: current)
    var next = waiting.first { item in item.paneID.map { shown[$0] != item.updatedAt } ?? false }
    if next == nil {
      shown = [:]
      next = waiting.first
    }
    if let next { show(next) }
    return next?.paneID
  }

  private mutating func show(_ item: PaneAttentionItem) {
    if let pane = item.paneID { shown[pane] = item.updatedAt }
  }
}
