import Foundation
import IbudoCore
import UserNotifications

public struct PaneStatusNotificationResponse: Sendable, Equatable {
  public let paneID: PaneContentID
  public init(paneID: PaneContentID) { self.paneID = paneID }
}

extension ImagePasteNotificationService {
  nonisolated static let paneStatusCategory = "pane-status"
  nonisolated static let paneStatusPaneIDKey = "pane_status_pane_id"

  /// One banner per pane: a repeat replaces the earlier one. Asks for permission the first time.
  public func notifyPaneStatus(
    title: String, subtitle: String, body: String, paneID: PaneContentID, sound: Bool
  ) async {
    preparePermission(eventID: nil, record: { _, _ in })
    _ = await permission?.value
    guard [.authorized, .provisional].contains(await client.authorization()) else { return }
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = Self.paneStatusCategory
    content.title = title
    content.subtitle = subtitle
    content.body = body
    if sound { content.sound = .default }
    content.userInfo = [Self.paneStatusPaneIDKey: paneID.rawValue]
    try? await client.add(
      UNNotificationRequest(
        identifier: "\(Self.paneStatusCategory)-\(paneID.rawValue)", content: content, trigger: nil))
  }

  public func bindPaneStatusResponseHandler(
    _ handler: @escaping (PaneStatusNotificationResponse) -> Void
  ) {
    paneStatusResponseHandler = handler
    let buffered = pendingPaneStatusResponses
    pendingPaneStatusResponses.removeAll()
    buffered.forEach(handler)
  }

  public func receivePaneStatus(_ response: PaneStatusNotificationResponse) {
    if let paneStatusResponseHandler { paneStatusResponseHandler(response) }
    else { pendingPaneStatusResponses.append(response) }
  }

  nonisolated static func paneStatusResponse(_ content: UNNotificationContent)
    -> PaneStatusNotificationResponse?
  {
    guard content.categoryIdentifier == paneStatusCategory,
      let id = content.userInfo[paneStatusPaneIDKey] as? String, !id.isEmpty
    else { return nil }
    return PaneStatusNotificationResponse(paneID: PaneContentID(id))
  }

  /// The user is back, so the banners in Notification Center are stale.
  static func removeDeliveredPaneStatusNotifications() async {
    let center = UNUserNotificationCenter.current()
    let delivered = await center.deliveredNotifications()
      .filter { $0.request.content.categoryIdentifier == paneStatusCategory }
      .map(\.request.identifier)
    center.removeDeliveredNotifications(withIdentifiers: delivered)
  }
}
