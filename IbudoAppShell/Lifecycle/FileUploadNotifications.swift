import Foundation
import IbudoCore
import UserNotifications

public struct FileUploadNotificationResponse: Sendable, Equatable {
  public let eventID: String
  public init(eventID: String) { self.eventID = eventID }
}

extension ImagePasteNotificationService {
  public func prepareUploadPermission(eventID: String) {
    if let permission {
      Task { [weak self] in
        _ = await permission.value
        guard let self else { return }
        let allowed = [.authorized, .provisional].contains(await client.authorization())
        recordUploadOutcome(allowed ? "permission_allowed" : "permission_denied", eventID)
      }
    } else {
      preparePermission(eventID: eventID, record: recordUploadOutcome)
    }
  }

  public func notifyUpload(eventID: String, outcome: String, basename: String? = nil) async {
    prepareUploadPermission(eventID: eventID)
    _ = await permission?.value
    guard [.authorized, .provisional].contains(await client.authorization()) else {
      recordUploadOutcome("notification_denied", eventID)
      return
    }
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = "file-upload"
    switch outcome {
    case "uploaded":
      content.title = "File uploaded"
      content.body = "Open the upload result or Activity to copy its remote path."
    case "skipped":
      content.title = "File skipped"
      content.body = "A file already exists at the destination."
    case "unconfirmed":
      content.title = "Upload confirmation unavailable"
      content.body = "The file may have been published. Check the destination before retrying."
    default:
      content.title = "File upload failed"
      content.body = "Open the upload result or Activity for details."
    }
    if let basename {
      let name = SensitiveDataRedaction().sanitizeNotificationText(
        (basename as NSString).lastPathComponent, maxLength: 140)
      if !name.isEmpty { content.body = "\(name)\n\(content.body)" }
    }
    content.userInfo = ["file_upload_event_id": eventID]
    do {
      try await client.add(UNNotificationRequest(identifier: "file-upload-\(eventID)", content: content, trigger: nil))
      recordUploadOutcome("notification_sent", eventID)
    } catch { recordUploadOutcome("notification_failed", eventID) }
  }

  public func bindUploadResponseHandler(_ handler: @escaping (FileUploadNotificationResponse) -> Void) {
    uploadResponseHandler = handler
    let buffered = pendingUploadResponses
    pendingUploadResponses.removeAll()
    buffered.forEach(handler)
  }

  public func receiveUpload(_ response: FileUploadNotificationResponse) {
    recordUploadOutcome("notification_response", response.eventID)
    if let uploadResponseHandler { uploadResponseHandler(response) }
    else { pendingUploadResponses.append(response) }
  }

  nonisolated static func uploadResponse(_ content: UNNotificationContent) -> FileUploadNotificationResponse? {
    guard content.categoryIdentifier == "file-upload",
      let id = content.userInfo["file_upload_event_id"] as? String, UUID(uuidString: id) != nil
    else { return nil }
    return FileUploadNotificationResponse(eventID: id)
  }
}
