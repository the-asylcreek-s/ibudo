import IbudoCore
import Observation

/// Per-pane program status from every source. The pane's bar reads the merged status directly;
/// `observe` pushes it to the tab glyph, and `attentionItems` feeds the inbox.
@MainActor
@Observable
public final class PaneStatusStore {
  public static let shared = PaneStatusStore()

  private var sources: [PaneContentID: PaneStatusSources] = [:]
  private struct Observer {
    weak var owner: AnyObject?
    let handler: (PaneContentID, PaneStatus) -> Void
  }
  private struct AcknowledgementObserver {
    weak var owner: AnyObject?
    let handler: ([PaneContentID]) -> Void
  }
  @ObservationIgnored private var observers: [Observer] = []
  @ObservationIgnored private var acknowledgementObservers: [AcknowledgementObserver] = []

  public init() {}

  public func status(for paneID: PaneContentID) -> PaneStatus {
    sources[paneID].map { PaneStatus(sources: $0) } ?? .none
  }

  public func records(for paneID: PaneContentID) -> [ProgramStatusRecord] {
    sources[paneID]?.records ?? []
  }

  /// OSC 9;4. Its expiry clears only this source.
  public func setProgress(_ status: PaneStatus, for paneID: PaneContentID) {
    update(paneID) { $0.progress = status }
  }

  public func setRecords(_ records: [ProgramStatusRecord], for paneID: PaneContentID) {
    update(paneID) { $0.records = records }
  }

  public func setNotification(_ notification: PaneNotificationAttention?, for paneID: PaneContentID) {
    update(paneID) { $0.notification = notification }
  }

  /// One item per pane that needs the user, has finished, or is working. Newest first.
  public var attentionItems: [PaneAttentionItem] {
    sources.compactMap { PaneAttentionItem(paneID: $0.key, sources: $0.value) }
      .sorted { ($0.updatedAt, $0.paneID.rawValue) > ($1.updatedAt, $1.paneID.rawValue) }
  }

  /// Panes that need the user or have finished: what the bell counts.
  public var attentionCount: Int {
    attentionItems.filter { $0.level != .working }.count
  }

  public func summary(for paneIDs: some Sequence<PaneContentID>) -> WorkspaceAttentionSummary {
    let ids = Array(paneIDs)
    return WorkspaceAttentionSummary(
      statuses: ids.map { status(for: $0) },
      items: ids.compactMap { id in sources[id].flatMap { PaneAttentionItem(paneID: id, sources: $0) } })
  }

  /// Pushes every merged-status change to `handler` until `owner` goes away. The handler must not
  /// retain `owner`.
  public func observe(
    _ owner: AnyObject, _ handler: @escaping (PaneContentID, PaneStatus) -> Void
  ) {
    observers.removeAll { $0.owner == nil || $0.owner === owner }
    observers.append(Observer(owner: owner, handler: handler))
  }

  /// Asks whoever owns these panes to acknowledge their finished records. Owners do not clear
  /// anything locally: the server's next metadata removes the records, so a failed acknowledgement
  /// leaves the row.
  public func requestAcknowledgement(of paneIDs: [PaneContentID]) {
    guard !paneIDs.isEmpty else { return }
    for observer in acknowledgementObservers { observer.handler(paneIDs) }
  }

  /// `handler` receives every acknowledgement request until `owner` goes away. It must ignore
  /// panes `owner` does not own and must not retain `owner`.
  public func onAcknowledge(_ owner: AnyObject, _ handler: @escaping ([PaneContentID]) -> Void) {
    acknowledgementObservers.removeAll { $0.owner == nil || $0.owner === owner }
    acknowledgementObservers.append(AcknowledgementObserver(owner: owner, handler: handler))
  }

  private func update(_ paneID: PaneContentID, _ change: (inout PaneStatusSources) -> Void) {
    let old = sources[paneID] ?? PaneStatusSources()
    var new = old
    change(&new)
    guard new != old else { return }
    let before = status(for: paneID)
    sources[paneID] = new.isEmpty ? nil : new
    let after = status(for: paneID)
    guard after != before else { return }
    for observer in observers { observer.handler(paneID, after) }
  }
}
