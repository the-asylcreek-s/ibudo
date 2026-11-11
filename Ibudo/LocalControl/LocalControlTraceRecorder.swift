import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics

@MainActor
struct LocalControlTraceRecorder {
  private let runtimeTraceRecorder: RuntimeTraceRecorder
  private let identity: LocalControlRuntimeIdentity

  init(runtimeTraceRecorder: RuntimeTraceRecorder, identity: LocalControlRuntimeIdentity) {
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.identity = identity
  }

  func recordRequest(
    request: LocalControlRequest?,
    response: LocalControlResponse,
    targetHandles: [String: String] = [:]
  ) {
    let span = runtimeTraceRecorder.startSpan(
      name: "local_control.request",
      category: .action,
      attributes: requestAttributes(request: request, targetHandles: targetHandles)
    )
    span.finish(
      status: response.ok ? .succeeded : .failed,
      attributes: responseAttributes(response)
    )
  }

  func recordTransportRejection(_ response: LocalControlResponse) {
    let span = runtimeTraceRecorder.startSpan(
      name: "local_control.request",
      category: .action,
      attributes: [
        "app.boot_id": .string(bound(identity.appBootID)),
        "local_control.rejection_stage": .string("transport"),
      ]
    )
    span.finish(
      status: .failed,
      attributes: responseAttributes(response)
    )
  }

  func recordLifecycleFailure(_ error: Error) {
    let span = runtimeTraceRecorder.startSpan(
      name: "local_control.lifecycle",
      category: .startup,
      attributes: [
        "app.boot_id": .string(bound(identity.appBootID)),
        "local_control.error": .string(bound(String(describing: error))),
      ]
    )
    span.finish(status: .failed)
  }

  private func requestAttributes(
    request: LocalControlRequest?,
    targetHandles: [String: String]
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "app.boot_id": .string(bound(identity.appBootID))
    ]
    guard let request else {
      return attributes
    }
    attributes["request.id"] = .string(bound(request.requestID))
    attributes["source.kind"] = .string(bound(request.source.kind))
    attributes["source.tool"] = .string(bound(request.source.tool))
    if let instanceID = request.source.instanceID {
      attributes["source.instance_id"] = .string(bound(instanceID))
    }
    switch request.intent {
    case .endpoint(let intent):
      attributes["intent.kind"] = .string(intent.rawValue)
    case .action(let kind, let actionRequest):
      attributes["intent.kind"] = .string(kind.rawValue)
      attributes["action.id"] = .string(bound(actionRequest.id.rawValue))
      if actionRequest.id == "tool.nvim.add_comment" {
        attributes["transport"] = .string("local")
        for (key, value) in [
          ("workspace", request.address?.originWorkspace ?? request.address?.workspace),
          ("workspace_tab", request.address?.originWorkspaceTab ?? request.address?.workspaceTab),
          ("pane", request.address?.originPane ?? request.address?.pane),
        ] {
          if let value, (try? LocalControlHandle.parse(value)) != nil {
            attributes["origin.\(key)"] = .string(bound(value))
          }
        }
      }
    }
    for (key, value) in targetHandles {
      attributes["target.\(key)"] = .string(bound(value))
    }
    return attributes
  }

  private func responseAttributes(_ response: LocalControlResponse)
    -> [String: RuntimeTraceAttributeValue]
  {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "local_control.ok": .bool(response.ok)
    ]
    if let requestID = response.requestID { attributes["request.id"] = .string(bound(requestID)) }
    if let error = response.error {
      attributes["control.error_code"] = .string(error.code.rawValue)
      if let diagnosticCode = error.diagnosticCode {
        attributes["diagnostic.code"] = .string(bound(diagnosticCode))
      }
    }
    return attributes
  }

  private func bound(_ value: String) -> String {
    String(value.prefix(128))
  }
}
