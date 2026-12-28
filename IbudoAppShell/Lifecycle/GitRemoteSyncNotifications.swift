import Foundation
import IbudoCore
import UserNotifications

extension ImagePasteNotificationService: GitRemoteSyncNotifying {
  nonisolated static let gitRemoteSyncCategory = "git-remote-sync"

  public func began(
    _ title: String, action: GitRemoteSyncAction, repositoryID: GitRepositoryID,
    operationID: GitOperationID, paneID: PaneContentID
  ) {
    var notice = Self.gitNotice(
      title, action: action, repositoryID: repositoryID, operationID: operationID)
    notice.paneID = paneID
    begin(notice)
  }

  public func dropped(operationID: GitOperationID) { drop(Self.gitNoticeID(operationID)) }

  /// Silent: the user started the operation and is watching for the result.
  public func notify(
    _ notice: GitRemoteSyncNotice, action: GitRemoteSyncAction, repositoryID: GitRepositoryID,
    operationID: GitOperationID
  ) async {
    let redaction = SensitiveDataRedaction()
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = Self.gitRemoteSyncCategory
    content.threadIdentifier = "\(Self.gitRemoteSyncCategory)-\(repositoryID.root)"
    content.title = redaction.sanitizeNotificationText(notice.title)
    content.subtitle = redaction.sanitizeNotificationText(notice.subtitle)
    content.body = redaction.sanitizeNotificationText(notice.body)
    var finished = Self.gitNotice(
      notice.title, action: action, repositoryID: repositoryID, operationID: operationID)
    finished.detail = notice.detail.isEmpty ? nil : notice.detail
    await deliver(finished, notice.isFailure ? .failed : .done, content: content)
  }

  private static func gitNoticeID(_ operationID: GitOperationID) -> String {
    "git-remote-\(operationID.rawValue)"
  }

  private static func gitNotice(
    _ title: String, action: GitRemoteSyncAction, repositoryID: GitRepositoryID,
    operationID: GitOperationID
  ) -> BellNotice {
    // Per action, so a fetch never clears the unseen failure of a push.
    let subject: [AnyHashable] = [repositoryID, GitRemoteSyncNotice.name(action)]
    return BellNotice(
      id: gitNoticeID(operationID), subject: subject, title: title,
      place: (repositoryID.root as NSString).lastPathComponent)
  }
}
