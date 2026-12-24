import AppKit
import Foundation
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
  var permission: Task<Bool, Never>?
  public var recordUploadOutcome: (String, String?) -> Void = { _, _ in }
  var uploadResponseHandler: ((FileUploadNotificationResponse) -> Void)?
  var pendingUploadResponses: [FileUploadNotificationResponse] = []
  var paneStatusResponseHandler: ((PaneStatusNotificationResponse) -> Void)?
  var pendingPaneStatusResponses: [PaneStatusNotificationResponse] = []
  public var recordOutcome: (String, String?) -> Void = { _, _ in }
  private var responseHandler: ((ImagePasteNotificationResponse) -> Void)?
  private var pendingResponses: [ImagePasteNotificationResponse] = []

  /// Tells the user about a failure when no banner can.
  let presentAlert: @MainActor (_ title: String, _ message: String) -> Void

  public init(
    client: ImagePasteNotificationClient,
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
    self.presentAlert = presentAlert
  }

  /// For notices that also cover successes: only a failure is worth an alert when banners are off.
  func alertIfBannersAreOff(title: String, message: String) async {
    guard !(await canShowBanner()) else { return }
    presentAlert(title, message)
  }

  private func canShowBanner() async -> Bool {
    guard [.authorized, .provisional].contains(await client.authorization()) else { return false }
    return await client.canPresentBanner()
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

  public func preparePermission(eventID: String? = nil) {
    preparePermission(eventID: eventID, record: recordOutcome)
  }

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

  public func notify(
    eventID: String, failed: Bool, uploaded: Bool, fileCount: Int? = nil,
    cancelled: Bool = false
  ) async {
    preparePermission(eventID: eventID)
    _ = await permission?.value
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
    if failed, !cancelled { await alertIfBannersAreOff(title: content.title, message: content.body) }
    guard [.authorized, .provisional].contains(await client.authorization()) else {
      recordOutcome("notification_denied", eventID)
      return
    }
    do {
      try await client.add(UNNotificationRequest(identifier: "image-paste-\(eventID)", content: content, trigger: nil))
      recordOutcome("notification_sent", eventID)
    } catch { recordOutcome("notification_failed", eventID) }
  }

  public func notifyComposerFailure(
    title: String = "Send Composer failed",
    message: String,
    fallback: (@MainActor (String) -> Void)? = nil
  ) async {
    preparePermission(eventID: nil, record: { _, _ in })
    _ = await permission?.value
    await notifyActionFailure(
      title: title, category: "composer-send-failure",
      message: message, fallback: fallback)
  }

  /// The server may have closed it, so this is not called a failure.
  public static let closeUnconfirmed =
    "The server did not confirm it. Check whether it is still open before you try again."

  public func notifyCloseFailure(
    message: String,
    isStillShown: @MainActor () -> Bool = { true },
    fallback: (@MainActor (String) -> Void)? = nil
  ) async {
    await notifyWorkspaceActionFailure(
      title: message == Self.closeUnconfirmed ? "Close not confirmed" : "Could not close",
      category: "close-action-failure", message: message,
      isStillShown: isStillShown, fallback: fallback)
  }

  /// Falls back to an alert when banners are off, so the warning is never silently dropped.
  public func notifySessionLayoutUnsaved() async {
    preparePermission(eventID: nil, record: { _, _ in })
    _ = await permission?.value
    await notifyWorkspaceActionFailure(
      title: "Workspace layout stopped updating",
      category: Self.sessionLayoutUnsavedCategory,
      message: "ibùdó lost its link to the terminal server. Relaunch ibùdó to continue.",
      isStillShown: { true })
  }

  public func notifyRemoteActionUnavailable(
    message: String, isStillShown: @MainActor () -> Bool = { true }
  ) async {
    await notifyWorkspaceActionFailure(
      title: "Action unavailable", category: "remote-action-unavailable", message: message,
      isStillShown: isStillShown)
  }

  public func notifyGestureFailure(title: String, message: String) async {
    await notifyWorkspaceActionFailure(
      title: title, category: "gesture-action-failure", message: message,
      isStillShown: { true })
  }

  public func notifyPasteFailure(message: String) async {
    await notifyWorkspaceActionFailure(
      title: "Paste failed", category: "gesture-action-failure", message: message,
      isStillShown: { true })
  }

  private func notifyWorkspaceActionFailure(
    title: String, category: String, message: String, isStillShown: @MainActor () -> Bool,
    fallback: (@MainActor (String) -> Void)? = nil
  ) async {
    await notifyActionFailure(
      title: title, category: category, message: message,
      canPresentBanner: await client.canPresentBanner(), isStillShown: isStillShown, fallback: fallback)
  }

  func notifyActionFailure(
    title: String,
    category: String,
    message: String,
    canPresentBanner: Bool = true,
    isStillShown: @MainActor () -> Bool = { true },
    fallback: (@MainActor (String) -> Void)? = nil
  ) async {
    func showAlert() {
      guard isStillShown() else { return }
      if let fallback {
        fallback(message)
        return
      }
      presentAlert(title, message)
    }
    guard canPresentBanner, [.authorized, .provisional].contains(await client.authorization()) else {
      showAlert()
      return
    }
    guard isStillShown() else { return }
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = category
    content.title = title
    content.body = message
    do {
      try await client.add(UNNotificationRequest(
        identifier: "\(category)-\(UUID().uuidString)", content: content, trigger: nil))
    } catch { showAlert() }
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
    let isImagePaste = notification.request.content.userInfo["image_paste_event_id"] is String
    let isUpload = Self.uploadResponse(notification.request.content) != nil
    let isComposerFailure = notification.request.content.categoryIdentifier == "composer-send-failure"
    let isCloseFailure = notification.request.content.categoryIdentifier == "close-action-failure"
    let isRemoteRefusal = notification.request.content.categoryIdentifier == "remote-action-unavailable"
    let isGestureFailure = notification.request.content.categoryIdentifier == "gesture-action-failure"
    let isLayoutUnsaved =
      notification.request.content.categoryIdentifier == Self.sessionLayoutUnsavedCategory
    let isDownload = [Self.fileDownloadCategory, Self.fileDownloadFailureCategory]
      .contains(notification.request.content.categoryIdentifier)
    let isGitRemoteSync =
      notification.request.content.categoryIdentifier == Self.gitRemoteSyncCategory
    // Posted only for a pane out of sight, and its content has a sound only when the user wants one.
    if notification.request.content.categoryIdentifier == Self.paneStatusCategory {
      completionHandler([.banner, .list, .sound])
      return
    }
    completionHandler(
      isImagePaste || isUpload || isComposerFailure || isCloseFailure || isRemoteRefusal
        || isGestureFailure || isLayoutUnsaved || isDownload || isGitRemoteSync
        ? [.banner, .list] : [])
  }

  public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void) {
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
       let id = response.notification.request.content.userInfo["image_paste_event_id"] as? String,
       UUID(uuidString: id) != nil {
      let failed = response.notification.request.content.userInfo["image_paste_failed"] as? Bool ?? true
      Task { @MainActor [weak self] in self?.receive(.init(eventID: id, failed: failed)) }
    }
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
       let upload = Self.uploadResponse(response.notification.request.content) {
      Task { @MainActor [weak self] in self?.receiveUpload(upload) }
    }
    if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
       let paneStatus = Self.paneStatusResponse(response.notification.request.content) {
      Task { @MainActor [weak self] in self?.receivePaneStatus(paneStatus) }
    }
    if let url = Self.downloadRevealURL(
      actionIdentifier: response.actionIdentifier, content: response.notification.request.content)
    {
      Task { @MainActor in Self.revealInFinder(url) }
    }
    completionHandler()
  }
}
