import IbudoCore
import Observation

/// Per-pane program status from every source. The pane's bar reads the merged status directly;
/// `observe` pushes it to the tab glyph, and `attentionItems` feeds the inbox.
///
/// Observation is keyed per pane (a subscript key path carrying the pane ID), so a progress tick in
/// one pane re-renders only the views that read that pane. Readers of every pane (the inbox) use
/// the `everyPane` key. A dictionary of per-pane objects is not used: nothing signals when a pane
/// closes, so its entries would never be released.
@MainActor
public final class PaneStatusStore: Observable {
  public static let shared = PaneStatusStore()

  private let registrar = ObservationRegistrar()
  private var _sources: [PaneContentID: PaneStatusSources] = [:]

  private struct EveryPane: Hashable {}
  private subscript(observing paneID: PaneContentID) -> PaneStatusSources? {
    registrar.access(self, keyPath: \.[observing: paneID])
    return _sources[paneID]
  }
  private subscript(observingEveryPane _: EveryPane) -> [PaneContentID: PaneStatusSources] {
    registrar.access(self, keyPath: \.[observingEveryPane: EveryPane()])
    return _sources
  }
  private struct Observer {
    weak var owner: AnyObject?
    let handler: (PaneContentID, PaneStatus) -> Void
  }
  private struct AcknowledgementObserver {
    weak var owner: AnyObject?
    let handler: ([PaneContentID]) -> Void
  }
  private struct AlertObserver {
    weak var owner: AnyObject?
    let handler: (PaneAlert) -> Void
  }
  @ObservationIgnored private var observers: [Observer] = []
  @ObservationIgnored private var acknowledgementObservers: [AcknowledgementObserver] = []
  @ObservationIgnored private var alertObservers: [AlertObserver] = []

  private enum Source: CaseIterable { case progress, records, notification, upload }
  private struct WeakOwner { weak var object: AnyObject? }
  /// True while `release` runs: its owner lost touch with the panes, which says nothing about them.
  @ObservationIgnored public private(set) var isReleasing = false
  /// Panes whose records `release` cleared and nobody has written since.
  @ObservationIgnored private var lostRecords: Set<PaneContentID> = []
  /// Who wrote each source last, so a retired owner clears only what it still holds.
  @ObservationIgnored private var owners: [PaneContentID: [Source: WeakOwner]] = [:]

  public init() {}

  public func status(for paneID: PaneContentID) -> PaneStatus {
    self[observing: paneID].map { PaneStatus(sources: $0) } ?? .none
  }

  public func records(for paneID: PaneContentID) -> [ProgramStatusRecord] {
    self[observing: paneID]?.records ?? []
  }

  public func attentionItem(for paneID: PaneContentID) -> PaneAttentionItem? {
    self[observing: paneID].flatMap { PaneAttentionItem(paneID: paneID, sources: $0) }
  }

  /// OSC 9;4. Its expiry clears only this source. `owner` is whoever keeps it current; see `release`.
  public func setProgress(
    _ status: PaneStatus, for paneID: PaneContentID, owner: AnyObject? = nil
  ) {
    update(paneID, .progress, owner: owner) { $0.progress = status }
  }

  public func setRecords(
    _ records: [ProgramStatusRecord], for paneID: PaneContentID, owner: AnyObject? = nil
  ) {
    update(paneID, .records, owner: owner) { $0.records = records }
    // After a lost connection "idle" or no records changes nothing here, but it is news to observers.
    if lostRecords.remove(paneID) != nil {
      let status = status(for: paneID)
      for observer in observers { observer.handler(paneID, status) }
    }
  }

  public func setNotification(
    _ notification: PaneNotificationAttention?, for paneID: PaneContentID, owner: AnyObject? = nil
  ) {
    update(paneID, .notification, owner: owner) { $0.notification = notification }
  }

  /// Percent of a paste upload in flight, or nil when none is. It only fills the pane's bar.
  public func setUpload(_ percent: Int?, for paneID: PaneContentID, owner: AnyObject? = nil) {
    update(paneID, .upload, owner: owner) { $0.upload = percent }
  }

  /// Clears every source `owner` wrote last. A replacement that has since written the same pane
  /// keeps its entry, whichever of the two runs first.
  public func release(owner: AnyObject) {
    isReleasing = true
    defer { isReleasing = false }
    for (paneID, held) in owners {
      for source in Source.allCases where held[source]?.object === owner {
        if source == .records { lostRecords.insert(paneID) }
        update(paneID, source, owner: nil) { sources in
          switch source {
          case .progress: sources.progress = .none
          case .records: sources.records = []
          case .notification: sources.notification = nil
          case .upload: sources.upload = nil
          }
        }
      }
    }
  }

  /// One item per pane that needs the user, has finished, or is working. Newest first.
  public var attentionItems: [PaneAttentionItem] {
    self[observingEveryPane: EveryPane()]
      .compactMap { PaneAttentionItem(paneID: $0.key, sources: $0.value) }
      .sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) }
  }

  public func summary(for paneIDs: some Sequence<PaneContentID>) -> WorkspaceAttentionSummary {
    let ids = Array(paneIDs)
    return WorkspaceAttentionSummary(
      statuses: ids.map { status(for: $0) },
      items: ids.compactMap { id in
        self[observing: id].flatMap { PaneAttentionItem(paneID: id, sources: $0) }
      })
  }

  /// Pushes every merged-status change to `handler` until `owner` goes away, and the first records
  /// after a `release` even if they change nothing, so a status can repeat. The handler must not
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

  /// Tells the notifier that a pane just started needing the user or just finished.
  public func raise(_ alert: PaneAlert) {
    for observer in alertObservers { observer.handler(alert) }
  }

  /// `handler` receives every raised alert until `owner` goes away. It must not retain `owner`.
  public func onAlert(_ owner: AnyObject, _ handler: @escaping (PaneAlert) -> Void) {
    alertObservers.removeAll { $0.owner == nil || $0.owner === owner }
    alertObservers.append(AlertObserver(owner: owner, handler: handler))
  }

  private func update(
    _ paneID: PaneContentID, _ source: Source, owner: AnyObject?,
    _ change: (inout PaneStatusSources) -> Void
  ) {
    let old = _sources[paneID] ?? PaneStatusSources()
    var new = old
    change(&new)
    // A write that changes nothing still claims the pane.
    owners[paneID, default: [:]][source] = owner.map { WeakOwner(object: $0) }
    if new.isEmpty { owners[paneID] = nil }
    guard new != old else { return }
    let before = old.isEmpty ? PaneStatus.none : PaneStatus(sources: old)
    registrar.withMutation(of: self, keyPath: \.[observing: paneID]) {
      registrar.withMutation(of: self, keyPath: \.[observingEveryPane: EveryPane()]) {
        _sources[paneID] = new.isEmpty ? nil : new
      }
    }
    let after = new.isEmpty ? PaneStatus.none : PaneStatus(sources: new)
    guard after != before else { return }
    for observer in observers { observer.handler(paneID, after) }
  }
}
