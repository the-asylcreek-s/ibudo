import Foundation
import IbudoCore
import Observation

/// Something ibùdó itself tells the user. Panes report through `PaneStatusStore`.
public struct BellNotice {
  public let id: String
  /// A new notice replaces the finished row with the same subject, such as a repository.
  public var subject: AnyHashable?
  public var title: String
  public var detail: String?
  /// Shown on the row when it has no pane, or its pane is gone: a repository, a server, a host.
  public var place: String?
  public var paneID: PaneContentID?
  /// What a click does. Without it, a click shows the pane.
  public var open: (@MainActor () -> Void)?

  public init(
    id: String, subject: AnyHashable? = nil, title: String, detail: String? = nil,
    place: String? = nil, paneID: PaneContentID? = nil, open: (@MainActor () -> Void)? = nil
  ) {
    self.id = id
    self.subject = subject
    self.title = title
    self.detail = detail
    self.place = place
    self.paneID = paneID
    self.open = open
  }
}

public enum BellOutcome: Sendable {
  /// `refused` answers something the user just clicked that ibùdó can't do.
  case done, failed, refused
}

/// ibùdó's own notices for the bell. They stay out of `PaneStatusStore`: a pane gives the inbox one
/// item, so an agent in the same pane would hide a Git run, and a ✓ on the tab would no longer mean
/// the agent finished.
@MainActor
@Observable
public final class BellStore {
  public static let shared = BellStore()

  /// The words beside the bell: what is running, then briefly how it ended.
  struct Words: Equatable {
    var level: PaneAttentionLevel
    var text: String
    /// A sentence to be read in full. Anything else keeps to one line.
    var wraps = false
  }

  private struct Entry {
    var notice: BellNotice
    var level: PaneAttentionLevel
    var server: String?
    var updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
  }

  private var entries: [Entry] = []
  private var result: Words?
  @ObservationIgnored private var resultExpiry: Task<Void, Never>?
  /// Called when a row that counts towards the bell comes or goes.
  @ObservationIgnored public var onCountChanged: (@MainActor () -> Void)?
  /// The server that owns a pane, nil for this Mac. The same folder on two Macs is two subjects.
  @ObservationIgnored public var server: @MainActor (PaneContentID) -> String? = { _ in nil }

  public init() {}

  var words: Words? {
    result
      ?? entries.last { $0.level == .working }.map { Words(level: $0.level, text: $0.notice.title) }
  }

  public var items: [PaneAttentionItem] {
    entries.map {
      PaneAttentionItem(
        paneID: $0.notice.paneID, level: $0.level, app: $0.notice.title, message: $0.notice.detail,
        updatedAt: $0.updatedAt, noticeID: $0.notice.id, place: $0.notice.place)
    }
  }

  func begin(_ notice: BellNotice) {
    showResult(nil)
    let entry = Entry(notice: notice, level: .working, server: notice.paneID.flatMap(server))
    removeEntries(replacedBy: entry)
    entries.append(entry)
    onCountChanged?()
  }

  /// `keepsRow` leaves the result in the bell until the user has seen it.
  func finish(_ notice: BellNotice, _ outcome: BellOutcome, keepsRow: Bool) {
    var notice = notice
    let running = entries.first { $0.notice.id == notice.id }
    notice.paneID = notice.paneID ?? running?.notice.paneID
    let level = PaneAttentionLevel.finished(outcome == .done ? .done : .failed)
    let entry = Entry(
      notice: notice, level: level, server: running?.server ?? notice.paneID.flatMap(server))
    removeEntries(replacedBy: entry)
    if keepsRow { entries.append(entry) }
    switch outcome {
    case .done: showResult(Words(level: level, text: notice.title), for: .seconds(2))
    case .failed: showResult(Words(level: level, text: notice.title), for: .seconds(4))
    case .refused:
      let sentence = notice.detail ?? notice.title
      showResult(Words(level: level, text: sentence, wraps: true), for: .seconds(6))
    }
    onCountChanged?()
  }

  /// Words with no row, for what already has its own.
  func say(_ text: String, level: PaneAttentionLevel) {
    showResult(Words(level: level, text: text), for: .seconds(4))
  }

  func drop(_ id: String) {
    entries.removeAll { $0.notice.id == id }
  }

  /// Nil marks every finished notice as seen.
  func markSeen(_ id: String? = nil) {
    entries.removeAll { $0.level != .working && (id == nil || $0.notice.id == id) }
    onCountChanged?()
  }

  func open(_ id: String, reveal: (PaneContentID) -> Void) {
    guard let notice = entries.first(where: { $0.notice.id == id })?.notice else { return }
    if let open = notice.open {
      open()
    } else if let paneID = notice.paneID {
      reveal(paneID)
    }
    markSeen(id)
  }

  private func removeEntries(replacedBy new: Entry) {
    entries.removeAll {
      $0.notice.id == new.notice.id
        || new.notice.subject != nil && $0.notice.subject == new.notice.subject
          && $0.server == new.server && $0.level != .working
    }
  }

  private func showResult(_ words: Words?, for duration: Duration = .zero) {
    resultExpiry?.cancel()
    result = words
    guard words != nil else { return }
    resultExpiry = Task { [weak self] in
      do { try await Task.sleep(for: duration) } catch { return }
      self?.result = nil
    }
  }
}
