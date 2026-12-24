import Foundation
import IbudoCore
import UserNotifications

extension ImagePasteNotificationService: GitRemoteSyncNotifying {
  nonisolated static let gitRemoteSyncCategory = "git-remote-sync"

  /// Silent: the user started the operation and is watching for the result. Asks for permission the first time.
  public func notify(
    _ notice: GitRemoteSyncNotice, repositoryID: GitRepositoryID, operationID: GitOperationID
  ) async {
    preparePermission(eventID: nil, record: { _, _ in })
    _ = await permission?.value
    let redaction = SensitiveDataRedaction()
    let title = redaction.sanitizeNotificationText(notice.title)
    let subtitle = redaction.sanitizeNotificationText(notice.subtitle)
    let body = redaction.sanitizeNotificationText(notice.body)
    if notice.isFailure {
      await alertIfBannersAreOff(
        title: title, message: [subtitle, body].filter { !$0.isEmpty }.joined(separator: "\n"))
    }
    guard [.authorized, .provisional].contains(await client.authorization()) else { return }
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = Self.gitRemoteSyncCategory
    content.threadIdentifier = "\(Self.gitRemoteSyncCategory)-\(repositoryID.root)"
    content.title = title
    content.subtitle = subtitle
    content.body = body
    try? await client.add(
      UNNotificationRequest(
        identifier: "git-remote-\(operationID.rawValue)", content: content, trigger: nil))
  }
}
