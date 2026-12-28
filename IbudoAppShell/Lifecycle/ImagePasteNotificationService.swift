import Accessibility
import AppKit
import Foundation
import IbudoCore
import UserNotifications

public struct ImagePasteNotificationResponse: Sendable, Equatable {
  public let eventID: String
  public let failed: Bool

  public init(eventID: String, failed: Bool) {
    self.eventID = eventID
    self.failed = failed
  }
}

@MainActor
public struct ImagePasteNotificationClient {
  public var authorization: @MainActor () async -> UNAuthorizationStatus
  public var requestAuthorization: @MainActor () async throws -> Bool
  public var add: @MainActor (UNNotificationRequest) async throws -> Void
  let canPresentBanner: @MainActor () async -> Bool

  public init(authorization: @escaping @MainActor () async -> UNAuthorizationStatus,
              requestAuthorization: @escaping @MainActor () async throws -> Bool,
              add: @escaping @MainActor (UNNotificationRequest) async throws -> Void,
              canPresentBanner: @escaping @MainActor () async -> Bool = { true }) {
    self.authorization = authorization
    self.requestAuthorization = requestAuthorization
    self.add = add
    self.canPresentBanner = canPresentBanner
  }

  public static var system: Self {
    // Resolved on use: touching the center at construction crashes processes without an app bundle (xctest).
    var center: UNUserNotificationCenter { .current() }
    return Self(authorization: { await center.notificationSettings().authorizationStatus },
      requestAuthorization: { try await center.requestAuthorization(options: [.alert, .sound, .badge]) },
      add: { try await center.add($0) },
      canPresentBanner: {
        let settings = await center.notificationSettings()
        return settings.alertSetting == .enabled && settings.alertStyle != .none
      })
  }
}

/// A modal alert opened from a main-actor task holds up every other one, such as the rest of an
/// upload, until it is dismissed. Opened from the run loop, it does not.
@MainActor
public func whenRunLoopIsIdle(_ body: @escaping @MainActor @Sendable () -> Void) {
  RunLoop.main.perform(inModes: [.default]) { MainActor.assumeIsolated(body) }
}

/// Retained by AppDelegate because UNUserNotificationCenter keeps its delegate weakly.
@MainActor
public final class ImagePasteNotificationService: NSObject, UNUserNotificationCenterDelegate {
  public static let shared = ImagePasteNotificationService(client: .system)
  let client: ImagePasteNotificationClient
  let bell: BellStore
  /// ibùdó is the active app and its main window is on screen.
  public var isInFront: @MainActor () -> Bool = { false }
  /// The "macOS notifications" setting.
  public var isMacOSEnabled: @MainActor () -> Bool = { true }
  var permission: Task<Bool, Never>?
  public var recordUploadOutcome: (String, String?) -> Void = { _, _ in }
  var uploadResponseHandler: ((FileUploadNotificationResponse) -> Void)?
  var pendingUploadResponses: [FileUploadNotificationResponse] = []
  var paneStatusResponseHandler: ((PaneStatusNotificationResponse) -> Void)?
  var pendingPaneStatusResponses: [PaneStatusNotificationResponse] = []
  public var recordOutcome: (String, String?) -> Void = { _, _ in }
  private var responseHandler: ((ImagePasteNotificationResponse) -> Void)?
  private var pendingResponses: [ImagePasteNotificationResponse] = []

  /// Warns about an unsaved layout when no banner can.
  let presentAlert: @MainActor (_ title: String, _ message: String) -> Void

  public init(
    client: ImagePasteNotificationClient,
    bell: BellStore = .shared,
    presentAlert: @escaping @MainActor (_ title: String, _ message: String) -> Void = { title, message in
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = message
      alert.alertStyle = .warning
      alert.addButton(withTitle: "OK")
      whenRunLoopIsIdle { alert.runModal() }
    }
  ) {
    self.client = client
    self.bell = bell
    self.presentAlert = presentAlert
  }

  public func install() {
    UNUserNotificationCenter.current().delegate = self
    UNUserNotificationCenter.current().setNotificationCategories(Self.fileDownloadNotificationCategories)
    Task { await Self.removeNotificationsOfEarlierLaunches() }
    Task { await Self.requestBadgesIfNeverAsked() }
  }

  /// Installs authorized before badges were requested have no "Badge application icon" setting, so
  /// the Dock badge never shows. Asking again with `.badge` adds the setting without a prompt; it
  /// starts off and the user turns it on in System Settings.
  private static func requestBadgesIfNeverAsked() async {
    let center = UNUserNotificationCenter.current()
    let settings = await center.notificationSettings()
    guard settings.authorizationStatus == .authorized, settings.badgeSetting == .notSupported
    else { return }
    _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
  }

  /// A new launch resumes saving, so an earlier "not saved" notice no longer applies. Nothing tracks
  /// the pane banners of an earlier launch, so they would never be withdrawn.
  private static func removeNotificationsOfEarlierLaunches() async {
    let center = UNUserNotificationCenter.current()
    let stale = await center.deliveredNotifications()
      .filter {
        [sessionLayoutUnsavedCategory, paneStatusCategory]
          .contains($0.request.content.categoryIdentifier)
      }
      .map(\.request.identifier)
    center.removeDeliveredNotifications(withIdentifiers: stale)
  }

  nonisolated static let sessionLayoutUnsavedCategory = "session-layout-unsaved"

  func preparePermission(eventID: String?, record: @escaping (String, String?) -> Void) {
    guard permission == nil else { return }
    permission = Task { [client] in
      let allowed: Bool
      switch await client.authorization() {
      case .notDetermined:
        do { allowed = try await client.requestAuthorization() }
        catch {
          record("permission_failed", eventID)
          return false
        }
      case .authorized, .provisional: allowed = true
      default: allowed = false
      }
      record(allowed ? "permission_allowed" : "permission_denied", eventID)
      return allowed
    }
  }

  /// Shows the work as running in the bell until `announce` or `drop` ends it.
  public func begin(_ notice: BellNotice) { bell.begin(redacted(notice)) }

  /// Ends a running notice that has nothing to say, such as a cancelled one.
  public func drop(_ id: String) { bell.drop(id) }

  /// The bell while ibùdó is in front, a macOS notification when it is not.
  /// Ends the running notice with the same id, if there is one.
  public func announce(_ notice: BellNotice, _ outcome: BellOutcome) async {
    await deliver(notice, outcome)
  }

  /// Words beside the bell with no row, for what already has its own.
  public func say(_ text: String, level: PaneAttentionLevel) {
    let text = SensitiveDataRedaction().sanitizeNotificationText(text)
    bell.say(text, level: level)
    AccessibilityNotification.Announcement(text).post()
  }

  /// `content` replaces the plain banner made from the notice, and `keepsRow` keeps a row even
  /// for something seen as it happened.
  func deliver(
    _ notice: BellNotice, _ outcome: BellOutcome, content: UNMutableNotificationContent? = nil,
    keepsRow: Bool = false, eventID: String? = nil,
    record: @escaping (String, String?) -> Void = { _, _ in }
  ) async {
    let notice = redacted(notice)
    let isSeen = isInFront()
    // Before any await, so the ring stops as soon as the work does.
    bell.finish(notice, outcome, keepsRow: outcome == .failed || keepsRow || !isSeen)
    if isSeen {
      AccessibilityNotification.Announcement(
        [notice.title, notice.detail].compactMap(\.self).joined(separator: ". ")
      ).post()
      return
    }
    guard isMacOSEnabled() else { return }
    preparePermission(eventID: eventID, record: record)
    _ = await permission?.value
    guard [.authorized, .provisional].contains(await client.authorization()) else {
      record("notification_denied", eventID)
      return
    }
    let banner = content ?? Self.content(title: notice.title, body: notice.detail ?? "")
    do {
      try await client.add(
        UNNotificationRequest(identifier: notice.id, content: banner, trigger: nil))
      record("notification_sent", eventID)
    } catch { record("notification_failed", eventID) }
  }

  private func redacted(_ notice: BellNotice) -> BellNotice {
    let redaction = SensitiveDataRedaction()
    var notice = notice
    notice.title = redaction.sanitizeNotificationText(notice.title)
    notice.detail = notice.detail.map { redaction.sanitizeNotificationText($0) }
    return notice
  }

  private static func content(title: String, body: String) -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    return content
  }

  public func notify(
    eventID: String, failed: Bool, uploaded: Bool, fileCount: Int? = nil,
    cancelled: Bool = false, paneID: PaneContentID? = nil
  ) async {
    let content = UNMutableNotificationContent()
    let noun = fileCount.map { $0 == 1 ? "File" : "Files" } ?? "Image"
    content.title =
      cancelled ? "\(noun) paste cancelled" : failed ? "\(noun) paste failed" : "\(noun) pasted"
    content.body = fileCount == nil ? (failed
      ? (uploaded ? "Image uploaded; path could not be pasted. Open Activity to copy the path."
        : "The image could not be pasted. Open Activity for details.")
      : "The image path was pasted into its terminal.") : failed
      ? (uploaded ? "\(noun) uploaded; paths could not be pasted. Open Activity to copy paths."
        : "\(noun) could not be pasted. Open Activity for details.")
      : "\(noun) paths were pasted into their terminal."
    content.userInfo = ["image_paste_event_id": eventID, "image_paste_failed": failed]
    let notice = BellNotice(
      id: "image-paste-\(eventID)", title: content.title,
      // A cancel with nothing uploaded has no more to say than its title.
      detail: cancelled && !uploaded ? nil : content.body, paneID: paneID,
      open: { [weak self] in self?.receive(.init(eventID: eventID, failed: failed)) })
    await deliver(
      notice, cancelled ? .refused : failed ? .failed : .done, content: content, eventID: eventID,
      record: recordOutcome)
  }

  public func notifyComposerFailure(
    title: String = "Send Composer failed", message: String
  ) async {
    let unconfirmed = message == ComposerSendDiagnosticCode.pasteOutcomeUnknownMessage
    await announce(
      Self.notice(
        unconfirmed ? "Send not confirmed" : title, message, idPrefix: "composer-send-failure"),
      unconfirmed ? .failed : .refused)
  }

  /// The server may have closed it, so this is not called a failure.
  public static let closeUnconfirmed =
    "The server did not confirm it. Check whether it is still open before you try again."

  public func notifyCloseFailure(
    message: String, isStillShown: @MainActor () -> Bool = { true }
  ) async {
    guard isStillShown() else { return }
    let unconfirmed = message == Self.closeUnconfirmed
    let title = unconfirmed ? "Close not confirmed" : "Could not close"
    await announce(
      Self.notice(title, message, idPrefix: "close-action-failure"),
      unconfirmed ? .failed : .refused)
  }

  /// Falls back to an alert when banners are off, so the warning is never silently dropped.
  public func notifySessionLayoutUnsaved() async {
    if isMacOSEnabled() {
      preparePermission(eventID: nil, record: { _, _ in })
      _ = await permission?.value
    }
    let content = Self.content(
      title: "Workspace layout stopped updating",
      body: "ibùdó lost its link to the terminal server. Relaunch ibùdó to continue.")
    content.categoryIdentifier = Self.sessionLayoutUnsavedCategory
    if await canShowBanner() {
      do {
        try await client.add(
          UNNotificationRequest(
            identifier: "\(Self.sessionLayoutUnsavedCategory)-\(UUID().uuidString)",
            content: content, trigger: nil))
        return
      } catch {}
    }
    presentAlert(content.title, content.body)
  }

  private func canShowBanner() async -> Bool {
    guard isMacOSEnabled(), [.authorized, .provisional].contains(await client.authorization()) else { return false }
    return await client.canPresentBanner()
  }

  public func notifyRemoteActionUnavailable(
    message: String, isStillShown: @MainActor () -> Bool = { true }
  ) async {
    guard isStillShown() else { return }
    await announce(
      Self.notice("Action unavailable", message, idPrefix: "remote-action-unavailable"), .refused)
  }

  /// `keepsRow` is for an action the server may still have done.
  public func notifyGestureFailure(title: String, message: String, keepsRow: Bool) async {
    // The id is the sentence, so a repeat replaces the earlier row and banner.
    await deliver(
      BellNotice(id: "gesture-action-failure-\(message)", title: title, detail: message), .refused,
      keepsRow: keepsRow)
  }

  public func notifyPasteFailure(message: String) async {
    await announce(Self.notice("Paste failed", message, idPrefix: "paste-failure"), .failed)
  }

  private static func notice(_ title: String, _ message: String, idPrefix: String) -> BellNotice {
    BellNotice(id: "\(idPrefix)-\(UUID().uuidString)", title: title, detail: message)
  }

  public func bindResponseHandler(_ handler: @escaping (ImagePasteNotificationResponse) -> Void) {
    responseHandler = handler
    let buffered = pendingResponses
    pendingResponses.removeAll()
    buffered.forEach(handler)
  }

  public func receive(_ response: ImagePasteNotificationResponse) {
    recordOutcome("notification_response", response.eventID)
    if let responseHandler { responseHandler(response) }
    else { pendingResponses.append(response) }
  }

  public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    // Reached while ibùdó is active: with its window minimized, or for a pane's sound in front.
    // Only pane notifications set a sound.
    completionHandler(Self.paneStatusPresentation(notification.request.content))
  }

  public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void) {
    let isDefault = response.actionIdentifier == UNNotificationDefaultActionIdentifier
    let content = response.notification.request.content
    var handled = false
    if isDefault, let id = content.userInfo["image_paste_event_id"] as? String,
       UUID(uuidString: id) != nil {
      let failed = content.userInfo["image_paste_failed"] as? Bool ?? true
      Task { @MainActor [weak self] in self?.receive(.init(eventID: id, failed: failed)) }
      handled = true
    }
    if isDefault, let upload = Self.uploadResponse(content) {
      Task { @MainActor [weak self] in self?.receiveUpload(upload) }
      handled = true
    }
    if isDefault, let paneStatus = Self.paneStatusResponse(content) {
      Task { @MainActor [weak self] in self?.receivePaneStatus(paneStatus) }
      handled = true
    }
    if let url = Self.downloadRevealURL(
      actionIdentifier: response.actionIdentifier, content: content)
    {
      Task { @MainActor in Self.revealInFinder(url) }
      handled = true
    }
    if isDefault || handled {
      let id = response.notification.request.identifier
      Task { @MainActor [weak self, handled] in self?.receiveClick(id, handled: handled) }
    }
    completionHandler()
  }

  /// `handled` means the click already opened what it is about, so only its row has to go.
  func receiveClick(_ id: String, handled: Bool) {
    if handled {
      bell.markSeen(id)
    } else {
      bell.open(id) { receivePaneStatus(.init(paneID: $0)) }
    }
  }
}
