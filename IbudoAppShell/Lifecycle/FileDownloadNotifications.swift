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

  /// Reports a finished download. A saved file gets a "Show in Finder" action; when banners are off
  /// an alert stands in, so neither result is silently dropped.
  public func notifyDownload(
    _ outcome: FileDownloadOutcome, fallback: (@MainActor (FileDownloadOutcome) -> Void)? = nil
  ) async {
    preparePermission(eventID: nil, record: { _, _ in })
    _ = await permission?.value
    switch outcome {
    case .failed(let name, let message):
      let title = name.map { "Download failed: \(Self.displayName($0))" } ?? "Download failed"
      let canPresentBanner = await client.canPresentBanner()
      var alert: (@MainActor (String) -> Void)?
      if let fallback { alert = { _ in fallback(outcome) } }
      await notifyActionFailure(
        title: title, category: Self.fileDownloadFailureCategory, message: message,
        canPresentBanner: canPresentBanner, fallback: alert)
    case .saved(let path):
      let url = URL(fileURLWithPath: path)
      let name = Self.displayName(url.lastPathComponent)
      guard await client.canPresentBanner(),
        [.authorized, .provisional].contains(await client.authorization())
      else {
        Self.showSaved(outcome, name: name, url: url, fallback: fallback)
        return
      }
      let content = UNMutableNotificationContent()
      content.categoryIdentifier = Self.fileDownloadCategory
      content.title = "Download complete"
      content.body = name
      content.userInfo = [Self.fileDownloadPathKey: path]
      do {
        try await client.add(
          UNNotificationRequest(
            identifier: "\(Self.fileDownloadCategory)-\(UUID().uuidString)", content: content,
            trigger: nil))
      } catch { Self.showSaved(outcome, name: name, url: url, fallback: fallback) }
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

  @MainActor private static func showSaved(
    _ outcome: FileDownloadOutcome, name: String, url: URL,
    fallback: (@MainActor (FileDownloadOutcome) -> Void)?
  ) {
    if let fallback {
      fallback(outcome)
      return
    }
    let alert = NSAlert()
    alert.messageText = "Download complete"
    alert.informativeText = name
    alert.addButton(withTitle: "Show in Finder")
    alert.addButton(withTitle: "OK")
    whenRunLoopIsIdle {
      if alert.runModal() == .alertFirstButtonReturn { revealInFinder(url) }
    }
  }
}
