import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import Testing

@Test func localControlDecodesLegacyActionIntentAsRun() throws {
  let request = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_1",
        "source": { "kind": "helper", "tool": "nvim", "version": "0.1.0", "instance_id": "nvim-1" },
        "address": { "window": "window:main", "workspace": "workspace:base", "workspace_tab": "tab:one", "pane": "pane:two" },
        "intent": { "action_id": "pane.focus_left", "payload": { "count": 2, "force": true, "name": "left", "empty": null } }
      }
      """))

  expectEqual(
    request.intent,
    .action(
      .run,
      ActionRequest(
        id: "pane.focus_left",
        payload: [
          "count": .number(2),
          "force": .bool(true),
          "name": .string("left"),
          "empty": .null,
        ])))
  expectNil(request.sourcePayloadValue(named: "tool"))
}

@Test func localControlRejectsMismatchedActionIntentKind() throws {
  let error = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_2",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "kind": "app.ping", "action_id": "pane.focus_left", "payload": {} }
    }
    """)

  expectEqual(error.code, .invalidRequest)
}

@Test func localControlDecodesEndpointOwnedIntents() throws {
  for kind in [
    "app.ping", "app.identify", "app.capabilities", "actions.list", "context.current", "layout.get",
    "ssh.profiles.list",
  ] {
    let request = try LocalControlRequest.decode(
      from: requestData(
        """
        {
          "protocol": "ibudo-control",
          "schema_version": 1,
          "request_id": "req_endpoint",
          "source": { "kind": "helper", "tool": "nvim" },
          "intent": { "kind": "\(kind)" }
        }
        """))

    expectEqual(request.intent, .endpoint(LocalControlEndpointIntent(rawValue: kind)!))
  }
}

@Test func localControlDecodesOpenSSHPreviewPath() throws {
  let request = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_import_preview",
        "source": { "kind": "helper", "tool": "cli" },
        "intent": {
          "kind": "ssh.import_openssh_config.preview",
          "payload": { "path": "/tmp/example-ssh-config" }
        }
      }
      """))
  #expect(request.intent == .endpoint(.sshImportPreview))
  #expect(request.endpointPayload == ["path": .string("/tmp/example-ssh-config")])
}

@Test func localControlDecodesTransferSourcePaths() throws {
  let request = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_transfer",
        "source": { "kind": "helper", "tool": "cli" },
        "intent": { "action_id": "transfer.start", "payload": { "source_paths": ["/tmp/example"] } }
      }
      """))
  guard case .action(.run, let action) = request.intent,
    case .string(let paths)? = action.payload["source_paths"]
  else {
    Issue.record("Expected transfer source paths in the action payload")
    return
  }
  #expect(try JSONDecoder().decode([String].self, from: Data(paths.utf8)) == ["/tmp/example"])
}

@Test func localControlHasNoToolContextIntents() {
  for kind in ["register", "update", "heartbeat", "unregister", "rebind"] {
    expectNil(LocalControlEndpointIntent(rawValue: "tool_context.nvim.\(kind)"))
    expectNil(LocalControlEndpointIntent(rawValue: "tool_context.tmux.\(kind)"))
  }
}

@Test func localControlEncodesCreatedHandlesAdditively() throws {
  let target = ["workspace_tab": "tab:source"]
  let result = ActionDispatchResult.succeeded(
    ActionDispatchReceipt(actionID: "workspace_tab.create"))
  let legacy = LocalControlResponse.localControlDispatchResponse(
    requestID: "create", result: result, canonicalTargetHandles: target)
  let created = LocalControlResponse.localControlDispatchResponse(
    requestID: "create", result: result, canonicalTargetHandles: target,
    createdHandles: ["workspace_tab": LocalControlHandle.tab("new").rawValue])
  let decoded = try JSONDecoder.localControl.decode(
    LocalControlResponse.self, from: created.encoded())
  #expect(decoded.target == legacy.target)
  #expect(decoded.data?["receipt"] == legacy.data?["receipt"])
  #expect(legacy.data?["created_handles"] == nil)
  #expect(decoded.data?["created_handles"] == .object(["workspace_tab": .string("tab:new")]))
}
