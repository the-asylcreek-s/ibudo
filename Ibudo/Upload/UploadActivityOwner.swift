import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoStorage

@MainActor
final class UploadActivityOwner {
  private struct Attempt {
    let span: RuntimeTraceSpan
    var lastProgress: TimeInterval = -1
  }
  private struct Batch {
    let span: RuntimeTraceSpan
    var failed = false
    var cancelled = false
    var alerted = false
  }
  private let store: any ActivityEventSink
  private let trace: RuntimeTraceRecorder
  private let notifications: ImagePasteNotificationService
  private let resultIsVisible: (UUID, UUID) -> Bool
  private let reveal: (UUID, UUID, UUID) -> Bool
  private let revealActivity: (String?, String) -> Bool
  private var attempts: [UUID: Attempt] = [:]
  private var batches: [UUID: Batch] = [:]
  private var pending: [FileUploadNotificationResponse] = []

  init(store: any ActivityEventSink, trace: RuntimeTraceRecorder,
       notifications: ImagePasteNotificationService,
       resultIsVisible: @escaping (UUID, UUID) -> Bool,
       reveal: @escaping (UUID, UUID, UUID) -> Bool,
       revealActivity: @escaping (String?, String) -> Bool) {
    self.store = store
    self.trace = trace
    self.notifications = notifications
    self.resultIsVisible = resultIsVisible
    self.reveal = reveal
    self.revealActivity = revealActivity
  }

  func bindNotifications() {
    notifications.recordUploadOutcome = { [weak self] outcome, eventID in
      self?.trace.startSpan(name: "ssh.file_upload.\(outcome)", category: .externalOperation,
        attributes: eventID.map { ["attempt_id": .string($0)] } ?? [:])
        .finish(status: outcome.hasSuffix("failed") ? .failed : .succeeded)
    }
    notifications.bindUploadResponseHandler { [weak self] response in
      Task { await self?.respond(response) }
    }
  }

  func receive(_ event: UploadPickerObservation) {
    let attributes = attributes(event)
    if event.phase == .batchStarted {
      batches[event.batchID] = Batch(span: trace.startSpan(name: "ssh.file_upload.batch",
        category: .externalOperation, attributes: attributes))
      return
    }
    if event.phase == .batchEnded {
      if let batch = batches.removeValue(forKey: event.batchID) {
        if batch.cancelled && !batch.failed { batch.span.cancel() }
        else { batch.span.finish(status: batch.failed ? .failed : .succeeded, attributes: attributes) }
      }
      return
    }
    guard let id = event.attemptID else { return }
    if event.phase == .attemptStarted {
      let span = trace.startSpan(name: "ssh.file_upload.attempt", category: .externalOperation,
        attributes: attributes, parent: batches[event.batchID]?.span.context)
      attempts[id] = Attempt(span: span)
      notifications.prepareUploadPermission(eventID: id.uuidString)
      do {
        try store.submit(ActivityEventDraft(id: id.uuidString, category: .ssh,
          eventType: "ssh.file_upload", severity: .info, status: .started,
          summary: event.folder == nil ? "Copying file" : "Copying folder",
          context: activityContext(event),
          traceID: span.context.traceID, spanID: span.context.spanID))
      } catch { persistenceFailed(id) }
    }
    guard var attempt = attempts[id] else { return }
    if event.phase == .progress {
      guard event.duration - attempt.lastProgress >= 1 else { return }
      attempt.lastProgress = event.duration
    }
    let outcome = event.error.map(errorCode) ?? event.result?.outcome.rawValue
    let finished = event.phase == .outcome
    let notStarted = event.error == .notStarted
    let cancelled = event.error == .cancelled || notStarted
    let unconfirmed = event.error == .unconfirmed
    let failed = event.error != nil && !cancelled && !unconfirmed
    var metadata = metadata(event)
    metadata["upload_outcome"] = outcome.map(ActivityMetadataValue.string)
    if let result = event.result, result.outcome == .uploaded {
      metadata.merge(UploadedFileRetainedPath.metadata(path: result.path, destinationIsLocal: event.destinationEndpoint.endpoint == .local)) { existing, _ in existing }
    }
    let fileSummary = unconfirmed ? "Copy confirmation unavailable" : notStarted ? "File not copied" : cancelled ? "File copy cancelled"
      : failed ? "File copy failed" : outcome == "uploaded" ? "File copied"
      : outcome == "skipped" ? "File skipped" : event.phase == .finalizing ? "Finalizing copy" : "Copying file"
    let folderSummary = unconfirmed ? "Copy confirmation unavailable" : notStarted ? "Folder not copied"
      : cancelled ? "Folder copy cancelled" : failed ? "Folder copy incomplete"
      : finished ? "Folder copied" : "Copying folder"
    let summary = event.folder == nil ? fileSummary : folderSummary
    var message = unconfirmed ? "The file may have been published. Check the destination before retrying."
      : event.error?.uploadPickerMessage
    if let folder = event.folder {
      let parts = [folder.summary, failed || unconfirmed ? message : nil].compactMap { $0 }
        .filter { !$0.isEmpty }
      message = finished && !parts.isEmpty ? parts.joined(separator: ". ") : nil
    }
    do {
      try store.submitReclassification(ActivityEventReclassification(eventID: id.uuidString,
        expectedCategory: .ssh, eventType: "ssh.file_upload",
        severity: failed ? .error : unconfirmed ? .warning : .info,
        status: unconfirmed || cancelled ? .blocked : failed ? .failed : finished ? .succeeded : .started,
        summary: event.basename.map { "\(summary): \($0)" } ?? summary, diagnosticCode: event.error.map { "file_upload_\(errorCode($0))" },
        metadata: metadata, message: message, durationMS: Int(max(0, event.duration) * 1_000)))
    } catch { persistenceFailed(id) }
    trace.startSpan(name: "ssh.file_upload.\(phase(event))", category: .externalOperation,
      attributes: attributes, parent: attempt.span.context).finish(status: failed ? .failed : .succeeded)
    attempts[id] = finished ? nil : attempt
    guard finished else { return }
    if cancelled { attempt.span.cancel(); batches[event.batchID]?.cancelled = true }
    else {
      attempt.span.finish(status: failed || unconfirmed ? .failed : .succeeded, attributes: attributes)
      if failed || unconfirmed { batches[event.batchID]?.failed = true }
    }
    let isVisible = resultIsVisible(event.pickerID, event.batchID)
    if !cancelled && (failed || unconfirmed || !isVisible) {
      // Alerts block, so a hidden batch gets one, not one per file.
      let alerts = (failed || unconfirmed) && !isVisible && batches[event.batchID]?.alerted != true
      if alerts { batches[event.batchID]?.alerted = true }
      Task { [notifications] in
        await notifications.notifyUpload(
          eventID: id.uuidString, outcome: outcome ?? "failed", basename: event.basename,
          folder: event.folder, alertsIfBannersAreOff: alerts)
      }
    }
  }

  private func activityContext(_ event: UploadPickerObservation) -> ActivityEventContext {
    let source = event.sourceEndpoint.endpoint
    let destination = event.destinationEndpoint.endpoint
    if let serverID = destination.owner.serverID ?? source.owner.serverID {
      return ActivityEventContext(scopeType: .host, scopeID: serverID)
    }
    if let pane = event.session {
      return ActivityEventContext(
        paneID: pane, paneKind: .sshTerminal, scopeType: .pane, scopeID: pane.rawValue)
    }
    return ActivityEventContext(scopeType: .app)
  }

  func retryPendingResponses() {
    let responses = pending
    pending.removeAll()
    for response in responses { Task { await respond(response) } }
  }
  private func respond(_ response: FileUploadNotificationResponse) async {
    guard let record = try? await store.readEvent(id: response.eventID), record.draft.eventType == "ssh.file_upload" else {
      if !revealActivity(nil, response.eventID) { pending.append(response) }
      return
    }
    let metadata = record.draft.metadata
    func string(_ key: String) -> String? {
      if case .string(let value) = metadata[key] { return value }
      return nil
    }
    if let picker = string("upload_picker_id").flatMap(UUID.init(uuidString:)),
      let batch = string("upload_batch_id").flatMap(UUID.init(uuidString:)),
      let attempt = UUID(uuidString: response.eventID), reveal(picker, batch, attempt) { return }
    if !revealActivity(string("upload_window_id"), response.eventID) { pending.append(response) }
  }
  private func persistenceFailed(_ id: UUID) {
    trace.startSpan(name: "ssh.file_upload.activity_write_failed", category: .storage,
      attributes: ["attempt_id": .string(id.uuidString)]).finish(status: .failed)
  }
  private func phase(_ event: UploadPickerObservation) -> String { String(describing: event.phase) }
  private func errorCode(_ error: SSHFileUploadError) -> String {
    if case .remote = error { return error.uploadProtocolErrorCode ?? "remote" }
    return String(describing: error)
  }
  private func metadata(_ event: UploadPickerObservation) -> [String: ActivityMetadataValue] {
    var values: [String: ActivityMetadataValue] = [
      "upload_picker_id": .string(event.pickerID.uuidString), "upload_batch_id": .string(event.batchID.uuidString),
      "upload_phase": .string(phase(event)), "upload_bytes": .number(Double(event.bytesTransferred)),
      "upload_expected_bytes": .number(Double(event.expectedBytes)),
      "upload_batch_bytes": .number(Double(event.batchTransferredBytes)),
      "upload_batch_total_bytes": .number(Double(event.batchTotalBytes)),
      "upload_batch_file_count": .number(Double(event.batchFileCount)),
      "upload_batch_completed_count": .number(Double(event.batchCompletedCount)),
      "upload_destination": .string(redacted(event.destination)), "upload_session_label": .string(redacted(event.sessionLabel))]
    values["upload_error_code"] = event.error?.uploadProtocolErrorCode.map(ActivityMetadataValue.string)
    values["upload_file_id"] = event.fileID.map { .string($0.uuidString) }
    values["upload_attempt_id"] = event.attemptID.map { .string($0.uuidString) }
    values["upload_window_id"] = event.originWindowID.map(ActivityMetadataValue.string)
    values["upload_basename"] = event.basename.map(ActivityMetadataValue.string)
    for (side, endpoint) in [("source", event.sourceEndpoint), ("destination", event.destinationEndpoint)] {
      let prefix = "upload_\(side)_"
      values[prefix + "kind"] = .string(endpoint.endpoint.kind.rawValue)
      values[prefix + "label"] = .string(redacted(endpoint.label))
      values[prefix + "path"] = .string(redacted(endpoint.path))
      values[prefix + "server_id"] = endpoint.endpoint.owner.serverID.map(ActivityMetadataValue.string)
      values[prefix + "pane_id"] = endpoint.endpoint.paneID.map { .string($0.rawValue) }
      values[prefix + "profile_id"] = endpoint.profileID.map { .string($0.uuidString) }
    }
    return values
  }
  private func redacted(_ value: String) -> String {
    SensitiveDataRedaction().sanitizeNotificationText(value, maxLength: 2_000)
  }
  private func attributes(_ event: UploadPickerObservation) -> [String: RuntimeTraceAttributeValue] {
    var values: [String: RuntimeTraceAttributeValue] = [
      "picker_id": .string(event.pickerID.uuidString), "batch_id": .string(event.batchID.uuidString),
      "phase": .string(phase(event)),
      "bytes": .number(Double(event.bytesTransferred)), "expected_bytes": .number(Double(event.expectedBytes)),
      "batch_bytes": .number(Double(event.batchTransferredBytes)),
      "batch_total_bytes": .number(Double(event.batchTotalBytes)), "duration_ms": .number(event.duration * 1_000)]
    values["pane_id"] = event.session.map { .string($0.rawValue) }
    values["error_code"] = event.error?.uploadProtocolErrorCode.map(RuntimeTraceAttributeValue.string)
    values["attempt_id"] = event.attemptID.map { .string($0.uuidString) }
    values["file_id"] = event.fileID.map { .string($0.uuidString) }
    values["outcome"] = (event.error.map(errorCode) ?? event.result?.outcome.rawValue).map(RuntimeTraceAttributeValue.string)
    for (side, endpoint) in [("source", event.sourceEndpoint), ("destination", event.destinationEndpoint)] {
      values[side + "_kind"] = .string(endpoint.endpoint.kind.rawValue)
      values[side + "_label"] = .string(redacted(endpoint.label))
      values[side + "_path"] = .string(redacted(endpoint.path))
      values[side + "_server_id"] = endpoint.endpoint.owner.serverID.map(RuntimeTraceAttributeValue.string)
      values[side + "_pane_id"] = endpoint.endpoint.paneID.map { .string($0.rawValue) }
      values[side + "_profile_id"] = endpoint.profileID.map { .string($0.uuidString) }
    }
    return values
  }
}
