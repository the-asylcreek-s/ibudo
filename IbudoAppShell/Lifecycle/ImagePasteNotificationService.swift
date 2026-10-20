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

  public init(authorization: @escaping @MainActor () async -> UNAuthorizationStatus,
              requestAuthorization: @escaping @MainActor () async throws -> Bool,
              add: @escaping @MainActor (UNNotificationRequest) async throws -> Void) {
    self.authorization = authorization
    self.requestAuthorization = requestAuthorization
    self.add = add
  }

  public static var system: Self {
    let center = UNUserNotificationCenter.current()
    return Self(authorization: { await center.notificationSettings().authorizationStatus },
      requestAuthorization: { try await center.requestAuthorization(options: [.alert, .sound]) },
      add: { try await center.add($0) })
  }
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
  public var recordOutcome: (String, String?) -> Void = { _, _ in }
  private var responseHandler: ((ImagePasteNotificationResponse) -> Void)?
  private var pendingResponses: [ImagePasteNotificationResponse] = []

  public init(client: ImagePasteNotificationClient) { self.client = client }

  public func install() { UNUserNotificationCenter.current().delegate = self }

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

  public func notify(eventID: String, failed: Bool, uploaded: Bool, fileCount: Int? = nil) async {
    preparePermission(eventID: eventID)
    _ = await permission?.value
    let authorization = await client.authorization()
    guard [.authorized, .provisional].contains(authorization) else {
      recordOutcome("notification_denied", eventID)
      return
    }
    let content = UNMutableNotificationContent()
    let noun = fileCount.map { $0 == 1 ? "File" : "Files" } ?? "Image"
    content.title = failed ? "\(noun) paste failed" : "\(noun) pasted"
    content.body = fileCount == nil ? (failed
      ? (uploaded ? "Image uploaded; path could not be pasted. Open Activity to copy the path."
        : "The image could not be pasted. Open Activity for details.")
      : "The image path was pasted into its terminal.") : failed
      ? (uploaded ? "\(noun) uploaded; paths could not be pasted. Open Activity to copy paths."
        : "\(noun) could not be pasted. Open Activity for details.")
      : "\(noun) paths were pasted into their terminal."
    content.userInfo = ["image_paste_event_id": eventID, "image_paste_failed": failed]
    do {
      try await client.add(UNNotificationRequest(identifier: "image-paste-\(eventID)", content: content, trigger: nil))
      recordOutcome("notification_sent", eventID)
    } catch { recordOutcome("notification_failed", eventID) }
  }

  public func notifyComposerFailure(
    message: String,
    fallback: @MainActor (String) -> Void = { message in
      let alert = NSAlert()
      alert.messageText = "Send Composer failed"
      alert.informativeText = message
      alert.alertStyle = .warning
      alert.addButton(withTitle: "OK")
      alert.runModal()
    }
  ) async {
    preparePermission(eventID: nil, record: { _, _ in })
    _ = await permission?.value
    guard [.authorized, .provisional].contains(await client.authorization()) else {
      fallback(message)
      return
    }
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = "composer-send-failure"
    content.title = "Send Composer failed"
    content.body = message
    do {
      try await client.add(UNNotificationRequest(
        identifier: "composer-send-\(UUID().uuidString)", content: content, trigger: nil))
    } catch { fallback(message) }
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
    completionHandler(isImagePaste || isUpload || isComposerFailure ? [.banner, .list] : [])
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
    completionHandler()
  }
}
