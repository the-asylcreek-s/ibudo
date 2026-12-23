import AppKit
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
final class SSHImagePasteOwner {
  final class Origin {
    weak var window: NSWindow?
    let workspaceID: WorkspaceID?
    let eventOrigin: SSHImagePasteOrigin
    init(window: NSWindow?, workspaceID: WorkspaceID?, eventOrigin: SSHImagePasteOrigin) {
      self.window = window
      self.workspaceID = workspaceID
      self.eventOrigin = eventOrigin
    }
  }
  private struct Operation {
    let origin: Origin
    let span: RuntimeTraceSpan
    var phase: SSHImagePastePhase
    var previousAt: Date
    var metadata: [String: ActivityMetadataValue]
  }
  struct PasteTarget: Hashable {
    let workspaceTabID: WorkspaceTabID?
    let paneContentID: PaneContentID
  }
  let presentation = ImagePastePresentation()
  private(set) var pasteTargets: Set<PasteTarget> = []
  private let setPaneLoading: (PasteTarget, Bool) -> Void
  private let store: any ActivityEventSink
  private let trace: RuntimeTraceRecorder
  private let notifications: ImagePasteNotificationService
  private let capture: (SSHImagePasteOrigin) -> Origin
  private let isOriginSelected: (Origin) -> Bool
  private let navigate: (Origin?, String, Bool) -> Bool
  private var operations: [UUID: Operation] = [:]
  private var origins: [String: Origin] = [:]
  private var pendingResponses: [ImagePasteNotificationResponse] = []

  init(store: any ActivityEventSink, trace: RuntimeTraceRecorder,
       notifications: ImagePasteNotificationService,
       capture: @escaping (SSHImagePasteOrigin) -> Origin,
       isOriginSelected: @escaping (Origin) -> Bool,
       navigate: @escaping (Origin?, String, Bool) -> Bool,
       setPaneLoading: @escaping (PasteTarget, Bool) -> Void = { _, _ in }) {
    self.store = store
    self.setPaneLoading = setPaneLoading
    self.trace = trace
    self.notifications = notifications
    self.capture = capture
    self.isOriginSelected = isOriginSelected
    self.navigate = navigate
  }

  func bindNotifications() {
    notifications.recordOutcome = { [weak self] outcome, eventID in
      self?.trace.startSpan(name: "ssh.image_paste.\(outcome)", category: .externalOperation,
        attributes: eventID.map { ["operation_id": .string($0)] } ?? [:])
        .finish(status: outcome.hasSuffix("failed") ? .failed : .succeeded)
    }
    notifications.bindResponseHandler { [weak self] in self?.respond($0) }
  }

  static func shouldNotifySuccess(appActive: Bool, windowVisible: Bool,
                                  windowSelected: Bool, tabSelected: Bool) -> Bool {
    !appActive || !windowVisible || !windowSelected || !tabSelected
  }

  func receive(_ event: SSHImagePasteEvent) {
    let id = event.operationID
    let noun = event.isFilePaste ? (event.fileCount == 1 ? "File" : "Files") : "Image"
    let lowerNoun = noun.lowercased()
    if event.phase == .captured {
      let origin = capture(event.origin)
      origins[id.uuidString] = origin
      notifications.preparePermission(eventID: id.uuidString)
      let span = trace.startSpan(name: "ssh.image_paste", category: .externalOperation,
        attributes: attributes(event), startedAt: event.capturedAt)
      operations[id] = Operation(origin: origin, span: span, phase: .captured,
        previousAt: event.capturedAt, metadata: [:])
      do {
        try store.submit(ActivityEventDraft(id: id.uuidString, occurredAt: event.capturedAt,
          category: .ssh, eventType: "ssh.image_paste", severity: .info, status: .started,
          summary: "Pasting \(lowerNoun)", context: ActivityEventContext(workspaceID: origin.workspaceID,
            workspaceTabID: event.origin.workspaceTabID, paneID: event.origin.paneContentID,
            paneKind: .sshTerminal, scopeType: .pane, scopeID: event.origin.paneContentID.rawValue),
          traceID: span.context.traceID, spanID: span.context.spanID))
      } catch { recordPersistenceFailure(event) }
    }
    guard var operation = operations[id] else { return }
    let elapsed = max(0, event.occurredAt.timeIntervalSince(event.capturedAt) * 1_000)
    let phaseDuration = max(0, event.occurredAt.timeIntervalSince(operation.previousAt) * 1_000)
    operation.metadata["image_paste_phase"] = .string(event.phase.rawValue)
    operation.metadata["paste_content_kind"] = .string(event.isFilePaste ? "files" : "image")
    operation.metadata["paste_file_count"] = .number(Double(event.fileCount))
    operation.metadata["image_paste_bytes"] = .number(Double(event.byteCount))
    operation.metadata["image_paste_process_generation"] = .string(String(describing: event.origin.processGeneration))
    operation.metadata["image_paste_\(event.phase.rawValue)_ms"] = .number(elapsed)
    operation.metadata["image_paste_window_id"] = event.origin.windowID.map(ActivityMetadataValue.string)
    if let clipboard = event.clipboardMetadata {
      operation.metadata["image_paste_offered_types"] = .string(clipboard.offeredTypes)
      operation.metadata["image_paste_source_type"] = clipboard.sourceType.map(ActivityMetadataValue.string)
      operation.metadata["image_paste_conversion"] = .string(clipboard.conversion.rawValue)
    }
    var phaseAttributes = attributes(event)
    phaseAttributes["elapsed_ms"] = .number(elapsed)
    phaseAttributes["previous_phase_ms"] = .number(phaseDuration)
    phaseAttributes["previous_phase"] = .string(operation.phase.rawValue)
    trace.startSpan(name: "ssh.image_paste.\(event.phase.rawValue)", category: .externalOperation,
      attributes: phaseAttributes, parent: operation.span.context,
      startedAt: event.occurredAt).finish(status: event.phase == .failed ? .failed : .succeeded)
    let failed = event.phase == .failed || event.phase == .cancelled
    let finished = failed || event.phase == .succeeded
    let uploaded = failed && event.remotePath != nil
    if uploaded, event.isFilePaste {
      operation.metadata.merge(FilePasteRetainedPaths.metadata(event.remotePaths)) { _, new in new }
    } else if uploaded, let path = event.remotePath {
      operation.metadata["image_paste_remote_path"] = .string(path)
    }
    let unsupported = event.diagnosticCode == "image_paste_unsupported_image"
    let summary = unsupported ? "Image paste failed" : uploaded ? (event.isFilePaste ? "\(noun) uploaded; paths could not be pasted" : "Image uploaded; path could not be pasted")
      : failed ? (event.phase == .cancelled ? "\(noun) paste cancelled" : "\(noun) upload failed")
      : event.phase == .succeeded ? "\(noun) pasted" : "Pasting \(lowerNoun)"
    do {
      try store.submitReclassification(ActivityEventReclassification(eventID: id.uuidString,
        expectedCategory: .ssh, eventType: "ssh.image_paste", severity: failed ? .error : .info,
        status: failed ? .failed : finished ? .succeeded : .started, summary: summary,
        diagnosticCode: event.diagnosticCode ?? (event.phase == .cancelled ? "image_paste_cancelled" : nil),
        metadata: operation.metadata,
        message: unsupported ? "Clipboard image could not be decoded or converted to PNG."
          : uploaded ? (event.isFilePaste ? "Uploaded files remain on the remote host. Copy paths or their containing directory from this event."
            : "The image remains on the remote host. Copy its path from this event.")
          : failed && event.isFilePaste ? Self.fileFailureMessage(event.diagnosticCode) : nil,
        durationMS: Int(elapsed)))
    } catch { recordPersistenceFailure(event) }
    operation.phase = event.phase
    operation.previousAt = event.occurredAt
    operations[id] = finished ? nil : operation
    updatePasteTargets()
    guard finished else { return }
    if event.phase == .cancelled { operation.span.cancel() }
    else { operation.span.finish(status: failed ? .failed : .succeeded) }
    if failed || !isOriginSelected(operation.origin) {
      Task { [notifications] in
        await notifications.notify(eventID: id.uuidString, failed: failed, uploaded: uploaded, fileCount: event.isFilePaste ? event.fileCount : nil)
      }
    }
  }

  func retryPendingResponses() {
    let pending = pendingResponses
    pendingResponses.removeAll()
    pending.forEach(respond)
  }

  private func respond(_ response: ImagePasteNotificationResponse) {
    if !navigate(origins[response.eventID], response.eventID, response.failed) {
      pendingResponses.append(response)
    }
  }

  /// Shows a spinner on each pane tab that has a paste in flight.
  private func updatePasteTargets() {
    let current = Set(operations.values.map {
      PasteTarget(workspaceTabID: $0.origin.eventOrigin.workspaceTabID,
        paneContentID: $0.origin.eventOrigin.paneContentID)
    })
    for target in current.subtracting(pasteTargets) { setPaneLoading(target, true) }
    for target in pasteTargets.subtracting(current) { setPaneLoading(target, false) }
    pasteTargets = current
  }

  private func attributes(_ event: SSHImagePasteEvent) -> [String: RuntimeTraceAttributeValue] {
    var values: [String: RuntimeTraceAttributeValue] = [
      "content_kind": .string(event.isFilePaste ? "files" : "image"),
      "file_count": .number(Double(event.fileCount)),
      "operation_id": .string(event.operationID.uuidString),
      "pane_id": .string(event.origin.paneContentID.rawValue),
      "process_generation": .string(String(describing: event.origin.processGeneration)),
      "phase": .string(event.phase.rawValue), "byte_count": .number(Double(event.byteCount))]
    values["workspace_tab_id"] = event.origin.workspaceTabID.map { .string($0.rawValue) }
    values["window_id"] = event.origin.windowID.map(RuntimeTraceAttributeValue.string)
    values["diagnostic_code"] = event.diagnosticCode.map(RuntimeTraceAttributeValue.string)
    if let clipboard = event.clipboardMetadata {
      values["clipboard_offered_types"] = .string(clipboard.offeredTypes)
      values["clipboard_source_type"] = clipboard.sourceType.map(RuntimeTraceAttributeValue.string)
      values["clipboard_conversion"] = .string(clipboard.conversion.rawValue)
    }
    return values
  }

  private static func fileFailureMessage(_ code: String?) -> String {
    switch code {
    case "file_paste_helperUnavailable": return "File paste requires the remote file helper to be ready."
    case "file_paste_sourceNotRegular": return "Paste supports regular files only, excluding folders, packages, and symbolic links."
    case "file_paste_sourceUnavailable": return "A copied file is missing, unreadable, or a symbolic link. Copy regular files and retry."
    case "file_paste_sourceChanged": return "A copied file changed during transfer. Copy it again and retry."
    case "file_paste_queueFull":
      return "Too many pastes are waiting for this terminal. Retry when they finish."
    case "file_paste_tooManyFiles":
      return "Paste supports up to 32 files at once. Copy fewer files and retry."
    default: return "The file batch could not be pasted. No paths were inserted."
    }
  }

  private func recordPersistenceFailure(_ event: SSHImagePasteEvent) {
    trace.startSpan(name: "ssh.image_paste.activity_write_failed", category: .storage,
      attributes: attributes(event)).finish(status: .failed)
  }
}
