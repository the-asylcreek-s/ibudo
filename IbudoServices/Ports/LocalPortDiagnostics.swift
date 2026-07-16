import Foundation
import IbudoCore
import IbudoDiagnostics

public struct LocalPortDiagnostics: Sendable {
  private let traceRecorder: RuntimeTraceRecorder

  public init(traceRecorder: RuntimeTraceRecorder) {
    self.traceRecorder = traceRecorder
  }

  public func startRefreshSpan(request: LocalPortRefreshRequest) -> RuntimeTraceSpan {
    traceRecorder.startSpan(
      name: "ports.scan.refresh",
      category: .asyncService,
      attributes: attributes(for: request)
    )
  }

  public func recordSnapshotDiagnostics(
    _ diagnostics: [LocalPortDiagnostic],
    span: RuntimeTraceSpan,
    commandLabel: String? = nil,
    timeout: TimeInterval? = nil,
    processCount: Int? = nil
  ) {
    diagnostics.forEach { diagnostic in
      let eventName: String?
      switch diagnostic.code {
      case .portsScanCommandFailed, .portsScanSpawnFailed, .portsScanTimeout, .portsScanOutputLimit:
        eventName = "ports.scan.command_failed"
      case .portsMetadataPartial:
        eventName = "ports.scan.metadata_partial"
      case .portsScanCancelled:
        eventName = "ports.scan.cancelled"
      case .portsScanUnavailable, .portsScanParseFailed, .portsStaleResultDiscarded:
        eventName = nil
      }

      guard let eventName else { return }
      span.addEvent(
        name: eventName,
        attributes: diagnosticAttributes(
          code: diagnostic.code,
          commandLabel: commandLabel,
          timeout: timeout,
          processCount: processCount
        )
      )
    }
  }

  public func recordStaleResultDiscarded(span: RuntimeTraceSpan, reason: String) {
    span.addEvent(
      name: "ports.scan.stale_result_discarded",
      attributes: ["reason": .string(reason)]
    )
  }

  public func finishRefreshSpan(_ span: RuntimeTraceSpan, snapshot: LocalPortSnapshot) {
    let attributes: [String: RuntimeTraceAttributeValue] = [
      "ports.status": .string(snapshot.status.rawValue),
      "ports.listener_count": .number(Double(snapshot.listeners.count)),
      "ports.process_count": .number(Double(processCount(in: snapshot))),
    ]

    switch snapshot.status {
    case .cancelled:
      span.cancel(attributes: attributes)
    case .failed, .unavailable:
      span.finish(status: .failed, attributes: attributes)
    case .idle, .refreshing, .ready, .empty, .partial:
      span.finish(status: .succeeded, attributes: attributes)
    }
  }

  private func attributes(for request: LocalPortRefreshRequest) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "ports.request_id": .string(request.requestID.rawValue),
      "ports.generation": .number(Double(request.refreshGeneration)),
      "ports.reason": .string(request.reason.rawValue),
      "ports.local_cwd_source": .string(request.context.localScanRoot == nil ? "none" : "local"),
    ]

    if let workspaceID = request.context.workspaceID {
      attributes["workspace.id"] = .string(workspaceID.rawValue)
    }
    if let workspaceTabID = request.context.workspaceTabID {
      attributes["workspace.tab_id"] = .string(workspaceTabID.rawValue)
    }
    if let paneContentID = request.context.paneContentID {
      attributes["pane.id"] = .string(paneContentID.rawValue)
    }
    if let remote = request.context.remoteContextState {
      attributes["ports.remote_process_capability_state"] = .string(
        "\(remote.processState.rawValue)/\(remote.capabilityState.rawValue)"
      )
    }

    return attributes
  }

  private func diagnosticAttributes(
    code: LocalPortDiagnosticCode,
    commandLabel: String?,
    timeout: TimeInterval?,
    processCount: Int?
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "diagnostic.code": .string(code.rawValue)
    ]
    if let commandLabel {
      attributes["ports.scanner_command_label"] = .string(commandLabel)
    }
    if let timeout {
      attributes["ports.timeout"] = .number(timeout)
    }
    if let processCount {
      attributes["ports.process_count"] = .number(Double(processCount))
    }
    return attributes
  }

  private func processCount(in snapshot: LocalPortSnapshot) -> Int {
    Set(snapshot.listeners.compactMap(\.process.pid)).count
  }
}
