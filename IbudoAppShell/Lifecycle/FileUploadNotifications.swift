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

  public func notifyUpload(
    eventID: String, outcome: String, basename: String? = nil,
    folder: UploadPickerFolderCounts? = nil, alertsIfBannersAreOff: Bool = false
  ) async {
    prepareUploadPermission(eventID: eventID)
    _ = await permission?.value
    let content = UNMutableNotificationContent()
    content.categoryIdentifier = "file-upload"
    switch outcome {
    case "uploaded":
      content.title = "File copied"
      content.body = "Open the copy result or Activity for details."
    case "skipped":
      content.title = "File skipped"
      content.body = "A file already exists at the destination."
    case "unconfirmed":
      content.title = "Copy confirmation unavailable"
      content.body = "The file may have been published. Check the destination before retrying."
    default:
      content.title = "File copy failed"
      content.body = "Open the copy result or Activity for details."
    }
    if let folder, outcome != "unconfirmed" {
      content.title = outcome == "uploaded" ? "Folder copied" : "Folder copy incomplete"
      content.body = folder.summary
    }
    if let basename {
      let name = SensitiveDataRedaction().sanitizeNotificationText(
        (basename as NSString).lastPathComponent, maxLength: 140)
      content.body = [name, content.body].filter { !$0.isEmpty }.joined(separator: "\n")
    }
    content.userInfo = ["file_upload_event_id": eventID]
    if alertsIfBannersAreOff {
      await alertIfBannersAreOff(title: content.title, message: content.body)
    }
    guard [.authorized, .provisional].contains(await client.authorization()) else {
      recordUploadOutcome("notification_denied", eventID)
      return
    }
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
