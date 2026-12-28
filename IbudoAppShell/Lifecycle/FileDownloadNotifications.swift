import AppKit
import Foundation
import IbudoCore
import UserNotifications

public enum FileDownloadOutcome: Sendable, Equatable {
  case saved(path: String)
  case failed(name: String?, message: String)
}

extension ImagePasteNotificationService {
  nonisolated static let fileDownloadCategory = "file-download"
  nonisolated static let fileDownloadFailureCategory = "file-download-failure"
  nonisolated static let showInFinderAction = "file-download-show-in-finder"
  nonisolated static let fileDownloadPathKey = "file_download_path"

  nonisolated static var fileDownloadNotificationCategories: Set<UNNotificationCategory> {
    [
      UNNotificationCategory(
        identifier: fileDownloadCategory,
        actions: [UNNotificationAction(identifier: showInFinderAction, title: "Show in Finder")],
        intentIdentifiers: [])
    ]
  }

  /// A saved file stays in the bell, where a click shows it in Finder.
  public func notifyDownload(_ outcome: FileDownloadOutcome) async {
    switch outcome {
    case .failed(let name, let message):
      let title = name.map { "Download failed: \(Self.displayName($0))" } ?? "Download failed"
      await announce(
        BellNotice(
          id: "\(Self.fileDownloadFailureCategory)-\(UUID().uuidString)", title: title,
          detail: message),
        .failed)
    case .saved(let path):
      let url = URL(fileURLWithPath: path)
      let name = Self.displayName(url.lastPathComponent)
      let content = UNMutableNotificationContent()
      content.categoryIdentifier = Self.fileDownloadCategory
      content.title = "Download complete"
      content.body = name
      content.userInfo = [Self.fileDownloadPathKey: path]
      let notice = BellNotice(
        id: "\(Self.fileDownloadCategory)-\(UUID().uuidString)", title: content.title, detail: name,
        open: { Self.revealInFinder(url) })
      await deliver(notice, .done, content: content, keepsRow: true)
    }
  }

  /// The file to reveal when the user acts on a download notification.
  nonisolated static func downloadRevealURL(
    actionIdentifier: String, content: UNNotificationContent
  ) -> URL? {
    guard content.categoryIdentifier == fileDownloadCategory,
      actionIdentifier == showInFinderAction
        || actionIdentifier == UNNotificationDefaultActionIdentifier,
      let path = content.userInfo[fileDownloadPathKey] as? String, path.hasPrefix("/")
    else { return nil }
    return URL(fileURLWithPath: path)
  }

  @MainActor static func revealInFinder(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  private nonisolated static func displayName(_ name: String) -> String {
    SensitiveDataRedaction().sanitizeNotificationText(
      (name as NSString).lastPathComponent, maxLength: 140)
  }
}
