import IbudoCore
import Observation

/// Per-pane program status. The pane's bar reads it directly; `onChange` pushes it to the tab glyph.
@MainActor
@Observable
public final class PaneStatusStore {
  public static let shared = PaneStatusStore()

  private var statuses: [PaneContentID: PaneStatus] = [:]
  private struct Observer {
    weak var owner: AnyObject?
    let handler: (PaneContentID, PaneStatus) -> Void
  }
  @ObservationIgnored private var observers: [Observer] = []

  public init() {}

  public func status(for paneID: PaneContentID) -> PaneStatus {
    statuses[paneID] ?? .none
  }

  public func set(_ status: PaneStatus, for paneID: PaneContentID) {
    guard self.status(for: paneID) != status else { return }
    statuses[paneID] = status == .none ? nil : status
    for observer in observers { observer.handler(paneID, status) }
  }

  /// Pushes every change to `handler` until `owner` goes away. The handler must not retain `owner`.
  public func observe(
    _ owner: AnyObject, _ handler: @escaping (PaneContentID, PaneStatus) -> Void
  ) {
    observers.removeAll { $0.owner == nil || $0.owner === owner }
    observers.append(Observer(owner: owner, handler: handler))
  }
}
