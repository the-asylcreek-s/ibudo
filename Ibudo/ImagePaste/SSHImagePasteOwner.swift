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
  let presentation = ImagePastePresentation()
  private let store: ActivityEventStore
  private let trace: RuntimeTraceRecorder
  private let notifications: ImagePasteNotificationService
  private let capture: (SSHImagePasteOrigin) -> Origin
  private let isOriginSelected: (Origin) -> Bool
  private let navigate: (Origin?, String, Bool) -> Bool
  private var operations: [UUID: Operation] = [:]
  private var origins: [String: Origin] = [:]
  private var pendingResponses: [ImagePasteNotificationResponse] = []

  init(store: ActivityEventStore, trace: RuntimeTraceRecorder,
       notifications: ImagePasteNotificationService,
       capture: @escaping (SSHImagePasteOrigin) -> Origin,
       isOriginSelected: @escaping (Origin) -> Bool,
       navigate: @escaping (Origin?, String, Bool) -> Bool) {
    self.store = store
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
    if event.phase == .captured {
      let origin = capture(event.origin)
      origins[id.uuidString] = origin
      notifications.preparePermission(eventID: id.uuidString)
      let span = trace.startSpan(name: "ssh.image_paste", category: .externalOperation,
        attributes: attributes(event), startedAt: event.capturedAt)
      operations[id] = Operation(origin: origin, span: span, phase: .captured,
        previousAt: event.capturedAt, metadata: [:])
      do {
        _ = try store.append(ActivityEventDraft(id: id.uuidString, occurredAt: event.capturedAt,
          category: .ssh, eventType: "ssh.image_paste", severity: .info, status: .started,
          summary: "Pasting image", context: ActivityEventContext(workspaceID: origin.workspaceID,
            workspaceTabID: event.origin.workspaceTabID, paneID: event.origin.paneContentID,
            paneKind: .sshTerminal, scopeType: .pane, scopeID: event.origin.paneContentID.rawValue),
          traceID: span.context.traceID, spanID: span.context.spanID))
      } catch { recordPersistenceFailure(event) }
    }
    guard var operation = operations[id] else { return }
    let elapsed = max(0, event.occurredAt.timeIntervalSince(event.capturedAt) * 1_000)
    let phaseDuration = max(0, event.occurredAt.timeIntervalSince(operation.previousAt) * 1_000)
    operation.metadata["image_paste_phase"] = .string(event.phase.rawValue)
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
    if uploaded, let path = event.remotePath {
      operation.metadata["image_paste_remote_path"] = .string(path)
    }
    let unsupported = event.diagnosticCode == "image_paste_unsupported_image"
    let summary = unsupported ? "Image paste failed" : uploaded ? "Image uploaded; path could not be pasted"
      : failed ? (event.phase == .cancelled ? "Image paste cancelled" : "Image upload failed")
      : event.phase == .succeeded ? "Image pasted" : "Pasting image"
    do {
      _ = try store.reclassify(ActivityEventReclassification(eventID: id.uuidString,
        expectedCategory: .ssh, eventType: "ssh.image_paste", severity: failed ? .error : .info,
        status: failed ? .failed : finished ? .succeeded : .started, summary: summary,
        diagnosticCode: event.diagnosticCode ?? (event.phase == .cancelled ? "image_paste_cancelled" : nil),
        metadata: operation.metadata,
        message: unsupported ? "Clipboard image could not be decoded or converted to PNG."
          : uploaded ? "The image remains on the remote host. Copy its path from this event." : nil,
        durationMS: Int(elapsed)))
    } catch { recordPersistenceFailure(event) }
    operation.phase = event.phase
    operation.previousAt = event.occurredAt
    operations[id] = finished ? nil : operation
    updateProgress()
    guard finished else { return }
    if event.phase == .cancelled { operation.span.cancel() }
    else { operation.span.finish(status: failed ? .failed : .succeeded) }
    if failed || !isOriginSelected(operation.origin) {
      Task { [notifications] in
        await notifications.notify(eventID: id.uuidString, failed: failed, uploaded: uploaded)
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

  private func updateProgress() {
    var progress: [String: ImagePasteProgress] = [:]
    for operation in operations.values {
      guard let window = operation.origin.eventOrigin.windowID else { continue }
      var count = progress[window, default: ImagePasteProgress()]
      if operation.phase == .captured || operation.phase == .queued { count.queued += 1 }
      else { count.running += 1 }
      progress[window] = count
    }
    presentation.progress = progress
  }

  private func attributes(_ event: SSHImagePasteEvent) -> [String: RuntimeTraceAttributeValue] {
    var values: [String: RuntimeTraceAttributeValue] = [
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

  private func recordPersistenceFailure(_ event: SSHImagePasteEvent) {
    trace.startSpan(name: "ssh.image_paste.activity_write_failed", category: .storage,
      attributes: attributes(event)).finish(status: .failed)
  }
}
