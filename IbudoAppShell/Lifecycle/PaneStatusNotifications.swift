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
  nonisolated static let paneStatusSoundOnlyKey = "pane_status_sound_only"

  /// One banner per pane: a repeat replaces the earlier one. Asks for permission the first time.
  public func notifyPaneStatus(
    title: String, subtitle: String, body: String, paneID: PaneContentID, sound: Bool,
    soundOnly: Bool = false, isStillWanted: @MainActor () -> Bool
  ) async {
    preparePermission(eventID: nil, record: { _, _ in })
    _ = await permission?.value
    guard [.authorized, .provisional].contains(await client.authorization()), isStillWanted()
    else { return }
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = Self.paneStatusCategory
    content.title = title
    content.subtitle = subtitle
    content.body = body
    if sound { content.sound = .default }
    content.userInfo = [Self.paneStatusPaneIDKey: paneID.rawValue]
    if soundOnly { content.userInfo[Self.paneStatusSoundOnlyKey] = true }
    try? await client.add(
      UNNotificationRequest(
        identifier: Self.paneStatusIdentifier(paneID), content: content, trigger: nil))
  }

  /// How macOS shows a notification that arrives while ibùdó is active.
  nonisolated static func paneStatusPresentation(_ content: UNNotificationContent)
    -> UNNotificationPresentationOptions
  {
    content.userInfo[paneStatusSoundOnlyKey] == nil ? [.banner, .list, .sound] : [.sound]
  }

  nonisolated static func paneStatusIdentifier(_ paneID: PaneContentID) -> String {
    "\(paneStatusCategory)-\(paneID.rawValue)"
  }

  /// The pane no longer needs the user, wherever they dealt with it.
  public static func removePaneStatusNotification(for paneID: PaneContentID) {
    UNUserNotificationCenter.current().removeDeliveredNotifications(
      withIdentifiers: [paneStatusIdentifier(paneID)])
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
}
