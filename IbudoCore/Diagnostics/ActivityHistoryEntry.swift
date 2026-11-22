import Foundation

/// Human-facing activity with bounded target labels, excluding raw metadata and payloads.
public struct ActivityHistoryEntry: Identifiable, Equatable, Sendable {
  public let id: String
  public let occurredAt: Date
  public let category: ActivityEventCategory
  public let status: ActivityEventStatus
  public let summary: String
  public let message: String?
  public let diagnosticCode: String?
  public let recovery: RecoveryKind?
  public let durationMS: Int?
  public let retainedRemotePath: String?
  public let retainedPathIsLocal: Bool
  public let retainedPathIsDirectory: Bool
  public let eventType: String
  public let action: String?
  public let producerLabel: String
  public let context: ActivityHistoryContext

  public init(record: ActivityEventRecord) {
    let draft = record.draft
    let redaction = SensitiveDataRedaction()
    func text(_ value: String, limit: Int) -> String {
      redaction.sanitizeNotificationText(value, maxLength: limit)
    }
    context = ActivityHistoryContext(draft: draft)
    id = draft.id
    occurredAt = draft.occurredAt
    category = draft.category
    status = draft.status
    summary = text(draft.summary, limit: 200)
    message = draft.message.map { text($0, limit: 2_000) }
    diagnosticCode = draft.diagnosticCode.map { text($0, limit: 160) }
    recovery = draft.recovery
    durationMS = draft.durationMS.map { max(0, $0) }
    retainedPathIsDirectory =
      FilePasteRetainedPaths.copyText(in: draft) == nil
      && FilePasteRetainedPaths.directory(in: draft) != nil
    // Only the acknowledged generated upload path is an actionable Copy target.
    if case .string(let path) = draft.metadata["image_paste_remote_path"],
      path.utf8.count < 256,
      path.range(
        of: #"\A/tmp/ibudo-paste-[0-9]{8}-[0-9]{6}-[A-Za-z0-9]{10}/image\.png\z"#,
        options: .regularExpression) != nil
    {
      retainedRemotePath = path
    } else {
      retainedRemotePath =
        FilePasteRetainedPaths.copyText(in: draft)
        ?? FilePasteRetainedPaths.directory(in: draft) ?? UploadedFileRetainedPath.path(in: draft)
    }
    retainedPathIsLocal =
      draft.eventType == "ssh.file_upload"
      && draft.metadata["upload_destination_kind"] == .string("local")
    eventType = text(draft.eventType, limit: 160)
    action = draft.actionID.map { text($0.rawValue, limit: 160) }
    func producerText(_ key: String) -> String? {
      guard case .string(let value) = draft.metadata[key],
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      return value
    }
    if producerText("producer_kind") == "server",
      let instance = producerText("producer_instance"), producerText("owning_server") != nil,
      let epoch = producerText("epoch"), instance == epoch
    {
      producerLabel = "Owner server"
    } else if producerText("producer_kind") == "client", producerText("producer_instance") != nil,
      draft.metadata["owning_server"] == nil, draft.metadata["epoch"] == nil
    {
      producerLabel = "Client"
    } else {
      producerLabel = "Legacy"
    }
  }
}
