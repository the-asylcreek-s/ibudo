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
  for kind in ["app.ping", "app.identify", "app.capabilities", "context.current"] {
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

@Test func localControlDecodesNvimEndpointPayloadsWithoutWideningActionPayloads() throws {
  let request = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_nvim_register",
        "source": { "kind": "helper", "tool": "nvim", "version": "0.1.0", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.register",
          "payload": {
            "cwd": "/repo",
            "current_file": "/repo/Sources/App.swift",
            "buffers": ["/repo/Sources/App.swift", "/repo/README.md"],
            "rpc_address": "/tmp/nvim.sock",
            "capabilities": ["open_file_current_window", "open_file_vertical_split"],
            "last_seen_at": "2026-07-03T09:00:00Z",
            "stale_after": 15
          }
        }
      }
      """))

  expectEqual(request.intent, .endpoint(.nvimRegister))
  guard case .registration(let registration) = request.nvimEndpointPayload
  else {
    Issue.record("Expected nvim registration payload")
    return
  }

  expectEqual(registration.cwd, "/repo")
  expectEqual(registration.currentFile, "/repo/Sources/App.swift")
  expectEqual(registration.buffers, ["/repo/Sources/App.swift", "/repo/README.md"])
  expectEqual(registration.rpcAddress, "/tmp/nvim.sock")
  expectEqual(registration.capabilities, [.openFileInCurrentWindow, .openFileInVerticalSplit])
  expectEqual(registration.lastSeenAt, ISO8601DateFormatter().date(from: "2026-07-03T09:00:00Z"))
  expectEqual(registration.staleAfter, 15)
  expectNil(registration.tmuxIdentity)

  let nestedActionPayloadError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_nested_action_payload_after_nvim",
      "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
      "intent": {
        "action_id": "tool.nvim.open_file",
        "payload": { "path": "/repo/file.swift", "nested": { "still": "rejected" } }
      }
    }
    """)
  expectEqual(nestedActionPayloadError.code, .invalidRequest)
}

@Test func localControlDecodesBoundedRecoveryTraceMetadataForLifecycleRegistration() throws {
  expectEqual(
    LocalControlRecoveryReasonCode.allCases.map(\.rawValue),
    [
      "endpoint_unavailable",
      "route_unavailable",
      "route_changed",
      "startup",
      "transport",
      "repeated_lifecycle_failure",
      "nvim_instance_mismatch",
      "app_boot_id_mismatch",
      "pane_not_found",
      "pane_stale",
      "nvim_instance_stale",
      "nvim_provider_unavailable",
    ]
  )
  let nvim = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_nvim_recovery",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.register",
          "payload": {
            "recovery": {
              "reason": "app_boot_id_mismatch",
              "attempt": 3,
              "binding_epoch": "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
              "was_suspended": true
            }
          }
        }
      }
      """))
  guard case .registration(let nvimPayload) = nvim.nvimEndpointPayload else {
    Issue.record("Expected nvim registration payload")
    return
  }
  expectEqual(nvimPayload.recovery?.reason, .appBootIDMismatch)
  expectEqual(nvimPayload.recovery?.attempt, 3)
  expectEqual(nvimPayload.recovery?.wasSuspended, true)

  let tmux = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_tmux_recovery",
        "source": { "kind": "helper", "tool": "tmux", "instance_id": "tmux-1" },
        "intent": {
          "kind": "tool_context.tmux.register",
          "payload": {
            "socket_path": "/private/tmp/tmux-501/default",
            "server_pid": 12345,
            "tmux_pane": "%3",
            "client_name": "client-1",
            "client_tty": "/dev/ttys001",
            "pane_tty": "/dev/ttys009",
            "recovery": {
              "reason": "endpoint_unavailable",
              "attempt": 2,
              "binding_epoch": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
              "was_suspended": false
            }
          }
        }
      }
      """))
  guard case .registration(let tmuxPayload) = tmux.tmuxEndpointPayload else {
    Issue.record("Expected tmux registration payload")
    return
  }
  expectEqual(tmuxPayload.recovery?.reason, .endpointUnavailable)
  expectEqual(tmuxPayload.recovery?.attempt, 2)
  expectEqual(tmuxPayload.recovery?.wasSuspended, false)
}

@Test func localControlRejectsMalformedRecoveryTraceMetadata() throws {
  for recovery in [
    #"{"reason":"","attempt":1,"binding_epoch":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}"#,
    #"{"reason":"/tmp/socket","attempt":1,"binding_epoch":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}"#,
    #"{"reason":"token_ghp_0123456789","attempt":1,"binding_epoch":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}"#,
    #"{"reason":"uid=501(asyl) gid=20(staff)","attempt":1,"binding_epoch":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}"#,
    #"{"reason":"endpoint_unavailable","attempt":0,"binding_epoch":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}"#,
    #"{"reason":"endpoint_unavailable","attempt":101,"binding_epoch":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"}"#,
    #"{"reason":"endpoint_unavailable","attempt":1,"binding_epoch":"not-an-epoch"}"#,
    #"{"reason":"endpoint_unavailable","attempt":1,"binding_epoch":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","raw_socket":"/tmp/secret"}"#,
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_bad_recovery",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.register",
          "payload": { "recovery": \(recovery) }
        }
      }
      """)
    expectEqual(error.code, .invalidRequest)
  }
}

@Test func localControlRejectsRecoveryMetadataInsideNestedNvimTmuxIdentity() throws {
  let error = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_nested_recovery",
      "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
      "intent": {
        "kind": "tool_context.nvim.register",
        "payload": {
          "tmux_identity": {
            "socket_path": "/private/tmp/tmux-501/default",
            "server_pid": 12345,
            "tmux_pane": "%3",
            "client_name": "client-1",
            "client_tty": "/dev/ttys001",
            "pane_tty": "/dev/ttys009",
            "recovery": { "reason": "nested", "attempt": 1 }
          }
        }
      }
    }
    """)
  expectEqual(error.code, .invalidRequest)
}

@Test func localControlDecodesNvimNestedTmuxIdentityAcrossLifecycle() throws {
  for (kind, expectedPayload) in [
    ("tool_context.nvim.register", "registration"),
    ("tool_context.nvim.update", "update"),
    ("tool_context.nvim.heartbeat", "heartbeat"),
    ("tool_context.nvim.unregister", "unregister"),
  ] {
    let request = try LocalControlRequest.decode(
      from: requestData(
        """
        {
          "protocol": "ibudo-control",
          "schema_version": 1,
          "request_id": "req_nvim_nested_identity",
          "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
          "intent": {
            "kind": "\(kind)",
            "payload": {
              "tmux_identity": {
                "socket_path": "/private/tmp/tmux-501/default",
                "server_pid": 12345,
                "tmux_pane": "%7",
                "client_name": "client-1",
                "client_tty": "/dev/ttys001",
                "pane_tty": "/dev/ttys009"
              }
            }
          }
        }
        """))

    let identity: LocalControlTmuxIdentityPayload?
    switch request.nvimEndpointPayload {
    case .registration(let payload):
      expectEqual(expectedPayload, "registration")
      identity = payload.tmuxIdentity
    case .update(let payload):
      expectEqual(expectedPayload, "update")
      identity = payload.tmuxIdentity
    case .heartbeat(let payload):
      expectEqual(expectedPayload, "heartbeat")
      identity = payload.tmuxIdentity
    case .unregister(let payload):
      expectEqual(expectedPayload, "unregister")
      identity = payload
    case nil:
      Issue.record("Expected nvim lifecycle payload")
      continue
    }

    expectEqual(identity?.socketPath, "/private/tmp/tmux-501/default")
    expectEqual(identity?.serverPID, 12_345)
    expectEqual(identity?.tmuxPane, "%7")
    expectEqual(identity?.clientName, "client-1")
    expectEqual(identity?.clientTTY, "/dev/ttys001")
    expectEqual(identity?.proofSource, "pane_tty")
    expectEqual(identity?.proofValue, "/dev/ttys009")
  }
}

@Test func localControlRejectsInvalidNestedNvimTmuxIdentity() throws {
  let longString = String(repeating: "x", count: LocalControlIntent.maxPayloadStringLength + 1)
  for malformedIdentity in [
    #"{}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "%7", "client_name": "client-1", "client_tty": "/dev/ttys001"}"#,
    #"{"socket_path": "", "server_pid": 12345, "tmux_pane": "%7", "client_name": "client-1", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 0, "tmux_pane": "%7", "client_name": "client-1", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": "12345", "tmux_pane": "%7", "client_name": "client-1", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "7", "client_name": "client-1", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "%7", "client_name": "client\u0001", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "%7", "client_name": "client-1", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009", "proof_source": "unsupported"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "%7", "client_name": "\#(longString)", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_bad_nvim_nested_identity",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.register",
          "payload": { "tmux_identity": \(malformedIdentity) }
        }
      }
      """)

    expectEqual(error.code, .invalidRequest)
  }
}

@Test func localControlRejectsInvalidLegacyTmuxPIDWithinNvimIdentity() throws {
  for tmux in [
    "/tmp/default,not-a-pid,0",
    "/tmp/default,,0",
    "/tmp/default,0,0",
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_bad_legacy_nvim_tmux_pid",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.register",
          "payload": {
            "tmux_identity": {
              "tmux": "\(tmux)",
              "tmux_pane": "%7",
              "tty": "/dev/ttys001"
            }
          }
        }
      }
      """)

    expectEqual(error.code, .invalidRequest)
  }
}

@Test func localControlRejectsNullNvimTmuxIdentityAcrossLifecycle() throws {
  for kind in [
    "tool_context.nvim.register",
    "tool_context.nvim.update",
    "tool_context.nvim.heartbeat",
    "tool_context.nvim.unregister",
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_null_nvim_tmux_identity",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "\(kind)",
          "payload": { "tmux_identity": null }
        }
      }
      """)

    expectEqual(error.code, .invalidRequest)
  }
}

@Test func localControlEndpointIntentsDoNotAddRebind() {
  expectNil(LocalControlEndpointIntent(rawValue: "tool_context.nvim.rebind"))
}

@Test func localControlDecodesNvimHeartbeatAndUnregisterPayloads() throws {
  let heartbeat = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_nvim_heartbeat",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.heartbeat",
          "payload": { "last_seen_at": "2026-07-03T09:00:01Z", "stale_after": 10 }
        }
      }
      """))

  expectEqual(heartbeat.intent, .endpoint(.nvimHeartbeat))
  guard case .heartbeat(let freshness) = heartbeat.nvimEndpointPayload
  else {
    Issue.record("Expected nvim heartbeat payload")
    return
  }

  expectEqual(freshness.lastSeenAt, ISO8601DateFormatter().date(from: "2026-07-03T09:00:01Z"))
  expectEqual(freshness.staleAfter, 10)

  let unregister = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_nvim_unregister",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.unregister",
          "payload": {}
        }
      }
      """))

  expectEqual(unregister.intent, .endpoint(.nvimUnregister))
  guard case .unregister = unregister.nvimEndpointPayload
  else {
    Issue.record("Expected nvim unregister payload")
    return
  }
}

@Test func localControlDecodesTmuxLifecyclePayloads() throws {
  let register = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_tmux_register",
        "source": { "kind": "helper", "tool": "tmux", "version": "0.1.0", "instance_id": "tmux-1" },
        "intent": {
          "kind": "tool_context.tmux.register",
          "payload": {
            "tmux": "/private/tmp/tmux-501/default,12345,0",
            "tmux_pane": "%3",
            "tty": "/dev/ttys001"
          }
        }
      }
      """))

  expectEqual(register.intent, .endpoint(.tmuxRegister))
  guard case .registration(let payload) = register.tmuxEndpointPayload else {
    Issue.record("Expected tmux registration payload")
    return
  }
  expectEqual(payload.tmux, "/private/tmp/tmux-501/default,12345,0")
  expectEqual(payload.tmuxPane, "%3")
  expectEqual(payload.tty, "/dev/ttys001")

  let update = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_tmux_update",
        "source": { "kind": "helper", "tool": "tmux", "instance_id": "tmux-1" },
        "intent": {
          "kind": "tool_context.tmux.update",
          "payload": {
            "tmux": "/private/tmp/tmux-501/default,12345,0",
            "tmux_pane": "%4",
            "tty": "/dev/ttys002"
          }
        }
      }
      """))

  expectEqual(update.intent, .endpoint(.tmuxUpdate))
  guard case .update(let updatePayload) = update.tmuxEndpointPayload else {
    Issue.record("Expected tmux update payload")
    return
  }
  expectEqual(updatePayload.tmuxPane, "%4")

  let heartbeat = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_tmux_heartbeat",
        "source": { "kind": "helper", "tool": "tmux", "instance_id": "tmux-1" },
        "intent": { "kind": "tool_context.tmux.heartbeat", "payload": {} }
      }
      """))

  expectEqual(heartbeat.intent, .endpoint(.tmuxHeartbeat))
  guard case .heartbeat = heartbeat.tmuxEndpointPayload else {
    Issue.record("Expected tmux heartbeat payload")
    return
  }

  let unregister = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_tmux_unregister",
        "source": { "kind": "helper", "tool": "tmux", "instance_id": "tmux-1" },
        "intent": { "kind": "tool_context.tmux.unregister", "payload": {} }
      }
      """))

  expectEqual(unregister.intent, .endpoint(.tmuxUnregister))
  guard case .unregister = unregister.tmuxEndpointPayload else {
    Issue.record("Expected tmux unregister payload")
    return
  }
}

@Test func localControlDecodesExplicitTmuxLifecyclePayloads() throws {
  let register = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_explicit_tmux_register",
        "source": { "kind": "helper", "tool": "tmux", "version": "0.1.0", "instance_id": "tmux-1" },
        "intent": {
          "kind": "tool_context.tmux.register",
          "payload": {
            "socket_path": "/private/tmp/tmux-501/default",
            "server_pid": 12345,
            "tmux_pane": "%3",
            "client_name": "client-1",
            "client_tty": "/dev/ttys001",
            "pane_tty": "/dev/ttys009"
          }
        }
      }
      """))

  expectEqual(register.intent, .endpoint(.tmuxRegister))
  guard case .registration(let payload) = register.tmuxEndpointPayload else {
    Issue.record("Expected tmux registration payload")
    return
  }
  expectEqual(payload.socketPath, "/private/tmp/tmux-501/default")
  expectEqual(payload.serverPID, 12345)
  expectEqual(payload.tmuxPane, "%3")
  expectEqual(payload.clientName, "client-1")
  expectEqual(payload.clientTTY, "/dev/ttys001")
  expectEqual(payload.proofSource, "pane_tty")
  expectEqual(payload.proofValue, "/dev/ttys009")
  expectNil(payload.tmux)
  expectNil(payload.tty)
}

@Test func localControlRequiresTmuxSourceForTmuxLifecycle() throws {
  let missingInstance = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_missing_tmux_instance",
      "source": { "kind": "helper", "tool": "tmux" },
      "intent": { "kind": "tool_context.tmux.register", "payload": { "tmux": "/tmp/default,1,0", "tmux_pane": "%1", "tty": "/dev/ttys001" } }
    }
    """)
  expectEqual(missingInstance.code, .unauthorizedSource)
  expectEqual(missingInstance.diagnosticCode, "tmux_instance_missing")

  let wrongTool = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_wrong_tmux_tool",
      "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
      "intent": { "kind": "tool_context.tmux.update", "payload": { "tmux": "/tmp/default,1,0", "tmux_pane": "%1", "tty": "/dev/ttys001" } }
    }
    """)
  expectEqual(wrongTool.code, .unsupportedSource)
  expectEqual(wrongTool.diagnosticCode, "unsupported_source_tool")
}

@Test func localControlRejectsMalformedTmuxLifecyclePayloads() throws {
  for malformedPayload in [
    #"{"tmux": "/tmp/default,1,0", "tmux_pane": "%1", "tty": "/dev/ttys001", "cwd": "/repo"}"#,
    #"{"tmux": "", "tmux_pane": "%1", "tty": "/dev/ttys001"}"#,
    #"{"tmux": "tmp/default,1,0", "tmux_pane": "%1", "tty": "/dev/ttys001"}"#,
    #"{"tmux": "/tmp/default,1,0", "tmux_pane": "1", "tty": "/dev/ttys001"}"#,
    #"{"tmux": "/tmp/default,1,0", "tmux_pane": "%٣", "tty": "/dev/ttys001"}"#,
    #"{"tmux": "/tmp/default,1,0", "tmux_pane": "%", "tty": "/dev/ttys001"}"#,
    #"{"tmux": "/tmp/default,1,0", "tmux_pane": "%1", "tty": ""}"#,
    #"null"#,
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_bad_tmux_payload",
        "source": { "kind": "helper", "tool": "tmux", "instance_id": "tmux-1" },
        "intent": {
          "kind": "tool_context.tmux.register",
          "payload": \(malformedPayload)
        }
      }
      """)
    expectEqual(error.code, .invalidRequest)
  }

  for malformedPayload in [#"{"reason": "done"}"#, #"[]"#, #""done""#, #"true"#, #"null"#] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_bad_tmux_empty_payload",
        "source": { "kind": "helper", "tool": "tmux", "instance_id": "tmux-1" },
        "intent": { "kind": "tool_context.tmux.unregister", "payload": \(malformedPayload) }
      }
      """)
    expectEqual(error.code, .invalidRequest)
  }
}

@Test func localControlRejectsMalformedExplicitTmuxLifecyclePayloads() throws {
  let longString = String(repeating: "x", count: LocalControlIntent.maxPayloadStringLength + 1)
  for malformedPayload in [
    #"{"socket_path": "relative/default", "server_pid": 12345, "tmux_pane": "%3", "client_name": "client-1", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "3", "client_name": "client-1", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "%3", "client_name": "", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "%3", "client_name": "client\u0001", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "%3", "client_name": "client-1", "client_tty": "/dev/ttys001"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "%3", "client_name": "client-1", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009", "cwd": "/repo"}"#,
    #"{"socket_path": "/private/tmp/tmux-501/default", "server_pid": 12345, "tmux_pane": "%3", "client_name": "\#(longString)", "client_tty": "/dev/ttys001", "pane_tty": "/dev/ttys009"}"#,
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_bad_explicit_tmux_payload",
        "source": { "kind": "helper", "tool": "tmux", "instance_id": "tmux-1" },
        "intent": {
          "kind": "tool_context.tmux.register",
          "payload": \(malformedPayload)
        }
      }
      """)
    expectEqual(error.code, .invalidRequest)
  }
}

@Test func localControlRequiresNvimSourceForNvimEndpointAndActions() throws {
  let missingInstance = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_missing_nvim_instance",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "kind": "tool_context.nvim.register", "payload": {} }
    }
    """)
  expectEqual(missingInstance.code, .unauthorizedSource)
  expectEqual(missingInstance.diagnosticCode, "nvim_instance_missing")

  let wrongTool = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_wrong_nvim_tool",
      "source": { "kind": "helper", "tool": "tmux", "instance_id": "tmux-1" },
      "intent": { "kind": "tool_context.nvim.update", "payload": {} }
    }
    """)
  expectEqual(wrongTool.code, .unsupportedSource)
  expectEqual(wrongTool.diagnosticCode, "unsupported_source_tool")

  let wrongActionTool = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_wrong_nvim_action_tool",
      "source": { "kind": "helper", "tool": "tmux", "instance_id": "tmux-1" },
      "intent": { "action_id": "tool.nvim.open_file", "payload": { "path": "/repo/file.swift" } }
    }
    """)
  expectEqual(wrongActionTool.code, .unsupportedSource)
  expectEqual(wrongActionTool.diagnosticCode, "unsupported_source_tool")
}

@Test func localControlBoundsNvimEndpointPayloadFields() throws {
  let longString = String(
    repeating: "x", count: TerminalContextProviderDetailLimits.maxStringLength + 5)
  let longBuffers = Array(
    repeating: "\"/repo/file.swift\"", count: TerminalContextProviderDetailLimits.maxListCount + 3
  )
  .joined(separator: ",")

  let request = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_nvim_bounded",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.update",
          "payload": {
            "cwd": "/repo/\(longString)",
            "current_file": "/repo/\(longString)",
            "buffers": [\(longBuffers)],
            "rpc_address": "/tmp/\(longString)"
          }
        }
      }
      """))

  expectEqual(request.intent, .endpoint(.nvimUpdate))
  guard case .update(let update) = request.nvimEndpointPayload
  else {
    Issue.record("Expected nvim update payload")
    return
  }

  expectEqual(update.cwd?.count, TerminalContextProviderDetailLimits.maxStringLength)
  expectEqual(update.currentFile?.count, TerminalContextProviderDetailLimits.maxStringLength)
  expectEqual(update.buffers.count, TerminalContextProviderDetailLimits.maxListCount)
  expectEqual(update.rpcAddress?.count, TerminalContextProviderDetailLimits.maxStringLength)
}

@Test func localControlRejectsMalformedNvimEndpointPayloads() throws {
  for malformedPayload in [
    #"{"cwd": "/repo", "unknown": true}"#,
    #"{"buffers": [{"path": "/repo/file.swift"}]}"#,
    #"{"capabilities": ["open_file_current_window"], "extra": []}"#,
    #"null"#,
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_bad_nvim_register_payload",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.register",
          "payload": \(malformedPayload)
        }
      }
      """)
    expectEqual(error.code, .invalidRequest)
  }

  for malformedPayload in [
    #"{"last_seen_at": "2026-07-03T09:00:01Z", "unknown": true}"#,
    #"{"last_seen_at": {"nested": true}}"#,
    #"null"#,
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_bad_nvim_heartbeat_payload",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.heartbeat",
          "payload": \(malformedPayload)
        }
      }
      """)
    expectEqual(error.code, .invalidRequest)
  }

  for malformedPayload in [
    #"{"reason": "done"}"#,
    #"[]"#,
    #""done""#,
    #"true"#,
    #"null"#,
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_bad_nvim_unregister_payload",
        "source": { "kind": "helper", "tool": "nvim", "instance_id": "nvim-1" },
        "intent": {
          "kind": "tool_context.nvim.unregister",
          "payload": \(malformedPayload)
        }
      }
      """)
    expectEqual(error.code, .invalidRequest)
  }
}

@Test func localControlRejectsMalformedAndUnsupportedEnvelopesWithStableCodes() throws {
  let invalidJSON = try localControlDecodeError("{")
  expectEqual(invalidJSON.code, .invalidJSON)

  let malformed = try localControlDecodeError(
    """
    { "protocol": "ibudo-control", "schema_version": 1 }
    """)
  expectEqual(malformed.code, .invalidRequest)

  let badProtocol = try localControlDecodeError(
    """
    {
      "protocol": "other",
      "schema_version": 1,
      "request_id": "req_3",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "kind": "app.ping" }
    }
    """)
  expectEqual(badProtocol.code, .unsupportedProtocol)

  let badSchema = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 2,
      "request_id": "req_4",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "kind": "app.ping" }
    }
    """)
  expectEqual(badSchema.code, .unsupportedProtocol)
}

@Test func localControlValidatesSourceFieldBounds() throws {
  let longTool = String(repeating: "a", count: LocalControlSource.maxToolLength + 1)
  let error = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_5",
      "source": { "kind": "helper", "tool": "\(longTool)" },
      "intent": { "kind": "app.ping" }
    }
    """)

  expectEqual(error.code, .unauthorizedSource)
  expectEqual(error.diagnosticCode, "malformed_source")

  let unsupportedSource = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_6",
      "source": { "kind": "remote", "tool": "nvim" },
      "intent": { "kind": "app.ping" }
    }
    """)
  expectEqual(unsupportedSource.code, .unsupportedSource)
}

@Test func localControlRejectsMalformedAddressHandlesAndSelectors() throws {
  for address in [
    "\"pane\": \"pane:%1\"",
    "\"pane\": \"bonsplit:1\"",
    "\"workspace\": \"workspace:#0\"",
    "\"workspace_tab\": \"tab:#x\"",
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_address",
        "source": { "kind": "helper", "tool": "nvim" },
        "address": { \(address) },
        "intent": { "kind": "app.ping" }
      }
      """)

    expectEqual(error.code, .invalidSelector)
  }
}

@Test func localControlRejectsOversizedRequestStrings() throws {
  let longAddress = String(repeating: "a", count: LocalControlAddress.maxAddressValueLength + 1)
  let addressError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_long_address",
      "source": { "kind": "helper", "tool": "nvim" },
      "address": { "pane": "pane:\(longAddress)" },
      "intent": { "kind": "app.ping" }
    }
    """)
  expectEqual(addressError.code, .invalidSelector)

  let longBootID = String(repeating: "b", count: LocalControlAddress.maxAppBootIDLength + 1)
  let bootError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_long_boot",
      "source": { "kind": "helper", "tool": "nvim" },
      "address": { "app_boot_id": "\(longBootID)" },
      "intent": { "kind": "app.ping" }
    }
    """)
  expectEqual(bootError.code, .invalidRequest)

  let longActionID = String(repeating: "c", count: LocalControlIntent.maxActionIDLength + 1)
  let actionError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_long_action",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "action_id": "\(longActionID)", "payload": {} }
    }
    """)
  expectEqual(actionError.code, .invalidRequest)

  let longPayloadKey = String(repeating: "d", count: LocalControlIntent.maxPayloadKeyLength + 1)
  let keyError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_long_key",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "action_id": "pane.focus_left", "payload": { "\(longPayloadKey)": true } }
    }
    """)
  expectEqual(keyError.code, .invalidRequest)

  let longPayloadString = String(
    repeating: "e", count: LocalControlIntent.maxPayloadStringLength + 1)
  let valueError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_long_value",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "action_id": "pane.focus_left", "payload": { "name": "\(longPayloadString)" } }
    }
    """)
  expectEqual(valueError.code, .invalidRequest)
}

@Test func localControlRejectsNestedActionPayloadsWithoutChangingScalarPayloads() throws {
  let scalarRequest = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_scalar_payload",
        "source": { "kind": "helper", "tool": "nvim" },
        "intent": { "action_id": "pane.focus_left", "payload": { "text": "ok", "count": 1, "flag": true, "empty": null } }
      }
      """))
  expectEqual(
    scalarRequest.intent,
    .action(
      .run,
      ActionRequest(
        id: "pane.focus_left",
        payload: [
          "text": .string("ok"),
          "count": .number(1),
          "flag": .bool(true),
          "empty": .null,
        ])))

  let nestedObjectError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_nested_object",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "action_id": "pane.focus_left", "payload": { "nested": { "value": "\(String(repeating: "x", count: LocalControlIntent.maxPayloadStringLength + 1))" } } }
    }
    """)
  expectEqual(nestedObjectError.code, .invalidRequest)

  let nestedArrayError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_nested_array",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "action_id": "pane.focus_left", "payload": { "nested": [true] } }
    }
    """)
  expectEqual(nestedArrayError.code, .invalidRequest)
}

@Test func localControlParsesHandlesAndSelectorsStrictly() throws {
  expectEqual(try LocalControlHandle.parse("window:main"), .window("main"))
  expectEqual(try LocalControlHandle.parse("workspace:base"), .workspace("base"))
  expectEqual(try LocalControlHandle.parse("tab:abc"), .tab("abc"))
  expectEqual(try LocalControlHandle.parse("slot:slot-a"), .slot("slot-a"))
  expectEqual(try LocalControlHandle.parse("pane:pane-a"), .pane("pane-a"))

  expectEqual(try LocalControlSelector.parse("window:main"), .windowMain)
  expectEqual(try LocalControlSelector.parse("workspace:active"), .workspaceActive)
  expectEqual(try LocalControlSelector.parse("workspace:#2"), .workspaceIndex(2))
  expectEqual(try LocalControlSelector.parse("tab:active"), .tabActive)
  expectEqual(try LocalControlSelector.parse("tab:#3"), .tabIndex(3))
  expectEqual(try LocalControlSelector.parse("pane:focused"), .paneFocused)
  expectEqual(try LocalControlSelector.parse("pane:last_terminal"), .paneLastTerminal)
  expectEqual(try LocalControlSelector.parse("pane:#4"), .paneIndex(4))

  for malformed in ["pane:%1", "bonsplit:1", "pane:", "workspace:#0", "workspace:#x"] {
    expectThrowsError(try LocalControlHandle.parse(malformed)) { error in
      expectEqual((error as? LocalControlRequestError)?.code, .invalidSelector)
    }
    expectThrowsError(try LocalControlSelector.parse(malformed)) { error in
      expectEqual((error as? LocalControlRequestError)?.code, .invalidSelector)
    }
  }
}

@Test func localControlRejectsOversizedRawHandlesAndSelectors() {
  let longRaw = "pane:" + String(repeating: "a", count: LocalControlHandle.maxRawLength + 1)

  expectThrowsError(try LocalControlHandle.parse(longRaw)) { error in
    expectEqual((error as? LocalControlRequestError)?.code, .invalidSelector)
  }
  expectThrowsError(try LocalControlSelector.parse(longRaw)) { error in
    expectEqual((error as? LocalControlRequestError)?.code, .invalidSelector)
  }
}

@Test func localControlEncodesStableSuccessAndFailureEnvelopes() throws {
  let success = LocalControlResponse.success(
    requestID: "req_ok",
    data: ["pong": .bool(true), "version": .string("0.1.0")],
    target: ["pane": "pane:pane-1"]
  )
  let successJSON = try decodeJSONObject(success.encoded())
  expectEqual(successJSON["ok"] as? Bool, true)
  expectEqual(successJSON["schema_version"] as? Int, 1)
  expectEqual(successJSON["request_id"] as? String, "req_ok")
  expectNil(successJSON["body"] as Any?)
  let data = try #require(successJSON["data"] as? [String: Any])
  expectEqual(data["pong"] as? Bool, true)
  expectEqual(data["version"] as? String, "0.1.0")
  let target = try #require(successJSON["target"] as? [String: Any])
  expectEqual(target["pane"] as? String, "pane:pane-1")

  let failure = LocalControlResponse.failure(
    requestID: "req_bad",
    code: .invalidSelector,
    diagnosticCode: "bad_pane_selector",
    detail: String(repeating: "x", count: LocalControlErrorDetail.maxDetailLength + 50)
  )
  let failureJSON = try decodeJSONObject(failure.encoded())
  let error = try #require(failureJSON["error"] as? [String: Any])
  expectEqual(failureJSON["ok"] as? Bool, false)
  expectNil(failureJSON["data"] as Any?)
  expectNil(failureJSON["target"] as Any?)
  expectEqual(error["code"] as? String, "invalid_selector")
  expectEqual(error["message"] as? String, "The request contains an invalid handle or selector.")
  expectEqual(error["diagnostic_code"] as? String, "bad_pane_selector")
  expectLessThanOrEqual(
    (error["detail"] as? String ?? "").count, LocalControlErrorDetail.maxDetailLength)
}

@Test func localControlEncodingFailureReturnsProtocolErrorEnvelope() throws {
  let response = LocalControlResponse.success(requestID: "req_nan", data: ["bad": .number(.nan)])
  let json = try decodeJSONObject(response.encoded())
  let error = try #require(json["error"] as? [String: Any])

  expectEqual(json["ok"] as? Bool, false)
  expectEqual(json["schema_version"] as? Int, 1)
  expectEqual(json["request_id"] as? String, "req_nan")
  expectEqual(error["code"] as? String, "internal_error")
}

@Test func localControlHelperDiscoveryProbeUsesPrivateRecordFallback() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let socketPath = directory.appendingPathComponent("c.sock").path
  let descriptor = try boundSocket(at: socketPath)
  defer { close(descriptor) }
  let record = LocalControlDiscoveryRecord(
    protocolName: LocalControlProtocol.name,
    schemaVersion: LocalControlProtocol.schemaVersion,
    appBootID: "boot-1",
    instanceID: "instance-1",
    pid: getpid(),
    bundleID: "dev.asyl.ibudo",
    socketPath: socketPath,
    startedAt: Date(timeIntervalSince1970: 100),
    capabilities: ["app.ping", "action.run"],
    actions: ["pane.focus_left"]
  )
  try JSONEncoder.localControl.encode(record)
    .write(to: directory.appendingPathComponent("endpoint.json"))

  let probe = LocalControlDiscoveryProbe.helperProbe(
    environment: [:],
    currentUserID: Int(getuid()),
    runtimeDirectory: directory,
    connect: { _ in .compatible(record) },
    now: { Date() }
  )

  switch probe.probe(requestID: "helper-record", expectedAppBootID: "boot-1") {
  case .compatible(let endpoint):
    expectEqual(endpoint.socketPath, socketPath)
  case .failure(let response):
    Issue.record(
      "Expected helper probe to use private record, got \(String(data: response.encoded(), encoding: .utf8) ?? "")"
    )
  }
}

@Test func localControlEncodesStableDecodeFailureEnvelopes() throws {
  let expectations: [(LocalControlErrorCode, String)] = [
    (
      .invalidJSON,
      #"{"error":{"code":"invalid_json","message":"The request body is not valid JSON."},"ok":false,"schema_version":1}"#
    ),
    (
      .invalidRequest,
      #"{"error":{"code":"invalid_request","message":"The request envelope is malformed."},"ok":false,"schema_version":1}"#
    ),
    (
      .unsupportedProtocol,
      #"{"error":{"code":"unsupported_protocol","message":"The control protocol or schema version is unsupported."},"ok":false,"schema_version":1}"#
    ),
  ]

  for (code, expected) in expectations {
    let encoded = LocalControlResponse.failure(requestID: nil, code: code).encoded()
    expectEqual(String(data: encoded, encoding: .utf8), expected)
  }
}

@Test func localControlEncodesTaskOnePublicFailureEnvelopeTable() throws {
  let expectations: [(LocalControlErrorCode, String)] = [
    (.invalidJSON, "The request body is not valid JSON."),
    (.invalidRequest, "The request envelope is malformed."),
    (.invalidSelector, "The request contains an invalid handle or selector."),
    (.unsupportedProtocol, "The control protocol or schema version is unsupported."),
    (.unauthorizedSource, "The request source is not authorized."),
    (.unsupportedSource, "The request source is unsupported."),
    (.appUnavailable, "No compatible Ibudo app endpoint is available."),
    (.controlUnavailable, "The Ibudo local control endpoint is unavailable."),
  ]

  for (code, message) in expectations {
    let json = try decodeJSONObject(
      LocalControlResponse.failure(requestID: "req_table", code: code).encoded()
    )
    let error = try #require(json["error"] as? [String: Any])
    expectEqual(json["ok"] as? Bool, false)
    expectEqual(json["schema_version"] as? Int, 1)
    expectEqual(json["request_id"] as? String, "req_table")
    expectEqual(error["code"] as? String, code.rawValue)
    expectEqual(error["message"] as? String, message)
  }
}

@Test func localControlDiscoveryRecordRoundTripsStableFields() throws {
  let record = localControlDiscoveryRecord(socketPath: "/tmp/ibudo.sock")
  let decoded = try JSONDecoder.localControl.decode(
    LocalControlDiscoveryRecord.self,
    from: JSONEncoder.localControl.encode(record)
  )

  expectEqual(decoded.protocolName, "ibudo-control")
  expectEqual(decoded.schemaVersion, 1)
  expectEqual(decoded.appBootID, "boot-1")
  expectEqual(decoded.instanceID, "instance-1")
  expectEqual(decoded.pid, 42)
  expectEqual(decoded.bundleID, "dev.asyl.ibudo")
  expectEqual(decoded.socketPath, "/tmp/ibudo.sock")
  expectEqual(decoded.capabilities, ["app.ping", "action.run"])
  expectEqual(decoded.actions, ["pane.focus_left"])
}

@Test func localControlDiscoveryRecordRejectsUnboundedFields() throws {
  let longString = String(repeating: "x", count: LocalControlDiscoveryRecord.maxStringLength + 1)
  expectThrowsError(
    try JSONDecoder.localControl.decode(
      LocalControlDiscoveryRecord.self,
      from: requestData(
        """
        {
          "protocol": "ibudo-control",
          "schema_version": 1,
          "app_boot_id": "\(longString)",
          "instance_id": "instance-1",
          "pid": 42,
          "bundle_id": "dev.asyl.ibudo",
          "socket_path": "/tmp/ibudo.sock",
          "started_at": "1970-01-01T00:01:40Z",
          "capabilities": ["app.ping"],
          "actions": ["pane.focus_left"]
        }
        """))
  )

  let tooManyCapabilities = Array(
    repeating: #""app.ping""#,
    count: LocalControlDiscoveryRecord.maxCapabilitiesCount + 1
  ).joined(separator: ",")
  expectThrowsError(
    try JSONDecoder.localControl.decode(
      LocalControlDiscoveryRecord.self,
      from: requestData(
        """
        {
          "protocol": "ibudo-control",
          "schema_version": 1,
          "app_boot_id": "boot-1",
          "instance_id": "instance-1",
          "pid": 42,
          "bundle_id": "dev.asyl.ibudo",
          "socket_path": "/tmp/ibudo.sock",
          "started_at": "1970-01-01T00:01:40Z",
          "capabilities": [\(tooManyCapabilities)],
          "actions": ["pane.focus_left"]
        }
        """))
  )

  let tooManyActions = Array(
    repeating: #""pane.focus_left""#,
    count: LocalControlDiscoveryRecord.maxActionsCount + 1
  ).joined(separator: ",")
  expectThrowsError(
    try JSONDecoder.localControl.decode(
      LocalControlDiscoveryRecord.self,
      from: requestData(
        """
        {
          "protocol": "ibudo-control",
          "schema_version": 1,
          "app_boot_id": "boot-1",
          "instance_id": "instance-1",
          "pid": 42,
          "bundle_id": "dev.asyl.ibudo",
          "socket_path": "/tmp/ibudo.sock",
          "started_at": "1970-01-01T00:01:40Z",
          "capabilities": ["app.ping"],
          "actions": [\(tooManyActions)]
        }
        """))
  )
}

@Test func localControlProbePrefersEnvironmentSocketAndValidatesEndpoint() throws {
  var checkedPID: Int32?
  let probe = LocalControlDiscoveryProbe(
    environment: ["IBUDO_SOCKET_PATH": "/env.sock"],
    discoveryRecord: {
      Issue.record("Discovery fallback should not be read")
      return nil
    },
    fileMetadata: { path in
      expectEqual(path, "/env.sock")
      return LocalControlEndpointFileMetadata(
        ownerUserID: 501,
        kind: .socket,
        modificationDate: Date(),
        processID: 42
      )
    },
    processIsAlive: { pid in
      checkedPID = pid
      return true
    },
    connect: { path in
      expectEqual(path, "/env.sock")
      return .compatible(localControlDiscoveryRecord(socketPath: path))
    },
    currentUserID: 501,
    now: { Date() }
  )

  switch probe.probe(requestID: "probe_env", expectedAppBootID: "boot-1") {
  case .compatible(let record):
    expectEqual(record.socketPath, "/env.sock")
    expectEqual(checkedPID, 42)
  case .failure(let response):
    Issue.record(
      "Expected compatible endpoint, got \(String(data: response.encoded(), encoding: .utf8) ?? "")"
    )
  }
}

@Test func localControlProbeConnectsEnvironmentSocketBeforeEndpointPIDValidation() throws {
  var checkedPID: Int32?
  var didConnect = false
  let probe = LocalControlDiscoveryProbe(
    environment: ["IBUDO_SOCKET_PATH": "/env.sock"],
    discoveryRecord: { nil },
    fileMetadata: { path in
      expectEqual(path, "/env.sock")
      return LocalControlEndpointFileMetadata(
        ownerUserID: 501,
        kind: .socket,
        modificationDate: Date()
      )
    },
    processIsAlive: { pid in
      checkedPID = pid
      return pid == 42
    },
    connect: { path in
      didConnect = true
      return .compatible(localControlDiscoveryRecord(socketPath: path))
    },
    currentUserID: 501,
    now: { Date() }
  )

  switch probe.probe(requestID: "probe_env_endpoint_pid", expectedAppBootID: "boot-1") {
  case .compatible(let record):
    expectTrue(didConnect)
    expectEqual(record.socketPath, "/env.sock")
    expectEqual(checkedPID, 42)
  case .failure(let response):
    Issue.record(
      "Expected compatible endpoint, got \(String(data: response.encoded(), encoding: .utf8) ?? "")"
    )
  }
}

@Test func localControlProbeAcceptsLiveEnvironmentSocketWithStaleModificationDate() throws {
  var didConnect = false
  let probe = LocalControlDiscoveryProbe(
    environment: ["IBUDO_SOCKET_PATH": "/env.sock"],
    discoveryRecord: { nil },
    fileMetadata: { _ in
      LocalControlEndpointFileMetadata(
        ownerUserID: 501,
        kind: .socket,
        modificationDate: Date(timeIntervalSince1970: 0)
      )
    },
    processIsAlive: { _ in true },
    connect: { path in
      didConnect = true
      return .compatible(localControlDiscoveryRecord(socketPath: path))
    },
    currentUserID: 501,
    now: {
      Date(timeIntervalSince1970: LocalControlDiscoveryProbe.endpointFreshnessInterval + 1)
    }
  )

  switch probe.probe(requestID: "probe_env_stale_mtime", expectedAppBootID: "boot-1") {
  case .compatible(let record):
    expectTrue(didConnect)
    expectEqual(record.socketPath, "/env.sock")
  case .failure(let response):
    Issue.record(
      "Expected compatible endpoint, got \(String(data: response.encoded(), encoding: .utf8) ?? "")"
    )
  }
}

@Test func localControlProbeRejectsDeadEnvironmentEndpoint() throws {
  let probe = LocalControlDiscoveryProbe(
    environment: ["IBUDO_SOCKET_PATH": "/env.sock"],
    discoveryRecord: { nil },
    fileMetadata: { _ in
      LocalControlEndpointFileMetadata(
        ownerUserID: 501,
        kind: .socket,
        modificationDate: Date(),
        processID: 42
      )
    },
    processIsAlive: { _ in false },
    connect: { _ in .compatible(localControlDiscoveryRecord(socketPath: "/env.sock")) },
    currentUserID: 501,
    now: { Date() }
  )

  expectProbeResultFailure(probe.probe(requestID: "probe_dead_env"), code: .appUnavailable)
}

@Test func localControlProbeFallsBackToDiscoveryRecord() throws {
  let probe = LocalControlDiscoveryProbe(
    environment: [:],
    discoveryRecord: { localControlDiscoveryRecord(socketPath: "/record.sock") },
    fileMetadata: { _ in
      LocalControlEndpointFileMetadata(ownerUserID: 501, kind: .socket, modificationDate: Date())
    },
    processIsAlive: { pid in pid == 42 },
    connect: { path in .compatible(localControlDiscoveryRecord(socketPath: path)) },
    currentUserID: 501,
    now: { Date() }
  )

  switch probe.probe(requestID: "probe_record", expectedAppBootID: "boot-1") {
  case .compatible(let record):
    expectEqual(record.socketPath, "/record.sock")
  case .failure:
    Issue.record("Expected discovery fallback endpoint")
  }
}

@Test func localControlProbeRejectsDiscoveryEndpointWithStaleSocketModificationDate() throws {
  let record = localControlDiscoveryRecord(socketPath: "/record.sock")
  var didConnect = false
  let probe = LocalControlDiscoveryProbe(
    environment: [:],
    discoveryRecord: { record },
    fileMetadata: { _ in
      LocalControlEndpointFileMetadata(
        ownerUserID: 501,
        kind: .socket,
        modificationDate: Date(timeIntervalSince1970: 0)
      )
    },
    processIsAlive: { _ in true },
    connect: { path in
      didConnect = true
      return .compatible(localControlDiscoveryRecord(socketPath: path))
    },
    currentUserID: 501,
    now: {
      Date(timeIntervalSince1970: LocalControlDiscoveryProbe.endpointFreshnessInterval + 1)
    }
  )

  expectProbeResultFailure(
    probe.probe(requestID: "probe_stale_mtime_connectable", expectedAppBootID: "boot-1"),
    code: .appUnavailable
  )
  expectFalse(didConnect)
}

@Test func localControlProbeClassifiesProtocolSchemaAndAvailabilityFailures() throws {
  let base = localControlDiscoveryRecord(socketPath: "/record.sock")

  expectProbeFailure(
    record: LocalControlDiscoveryRecord(
      protocolName: "other",
      schemaVersion: 1,
      appBootID: base.appBootID,
      instanceID: base.instanceID,
      pid: base.pid,
      bundleID: base.bundleID,
      socketPath: base.socketPath,
      startedAt: base.startedAt,
      capabilities: base.capabilities,
      actions: base.actions
    ),
    code: .unsupportedProtocol
  )
  expectProbeFailure(record: base.with(schemaVersion: 2), code: .unsupportedProtocol)
  expectProbeFailure(record: base.with(appBootID: "old-boot"), code: .appUnavailable)
  expectProbeFailure(record: base.with(pid: 999), alive: false, code: .appUnavailable)
  expectProbeFailure(record: base, ownerUserID: 502, code: .appUnavailable)
  expectProbeFailure(record: base, fileKind: .regular, code: .appUnavailable)
  expectProbeFailure(
    record: base,
    modificationDate: Date(timeIntervalSince1970: 0),
    now: Date(timeIntervalSince1970: LocalControlDiscoveryProbe.endpointFreshnessInterval + 1),
    connect: .unreachable,
    code: .appUnavailable
  )
  expectProbeFailure(record: base, connect: .unreachable, code: .appUnavailable)
  expectProbeFailure(record: base, connect: .controlUnavailable, code: .controlUnavailable)
}

private func requestData(_ json: String) -> Data {
  Data(json.utf8)
}

private func temporaryDirectory() throws -> URL {
  let url = URL(fileURLWithPath: "/tmp", isDirectory: true)
    .appendingPathComponent("ibudo-lc-\(UUID().uuidString.prefix(8))", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

private func boundSocket(at path: String) throws -> Int32 {
  let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
  guard descriptor >= 0 else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  do {
    try withSockaddr(path: path) { pointer, length in
      guard Darwin.bind(descriptor, pointer, length) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }
  } catch {
    close(descriptor)
    throw error
  }
  return descriptor
}

private func withSockaddr<Result>(
  path: String,
  _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Result
) throws -> Result {
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let length = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + path.utf8.count + 1
  let sunPathSize = MemoryLayout.size(ofValue: address.sun_path)
  address.sun_len = UInt8(length)
  path.withCString { source in
    withUnsafeMutablePointer(to: &address.sun_path.0) { destination in
      _ = strncpy(destination, source, sunPathSize)
    }
  }
  return try withUnsafePointer(to: &address) {
    try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      try body($0, socklen_t(length))
    }
  }
}

private func localControlDecodeError(_ json: String) throws -> LocalControlRequestError {
  do {
    _ = try LocalControlRequest.decode(from: requestData(json))
  } catch let error as LocalControlRequestError {
    return error
  }
  throw TestFailure("Expected LocalControlRequestError")
}

private func decodeJSONObject(_ data: Data) throws -> [String: Any] {
  try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

private func localControlDiscoveryRecord(socketPath: String) -> LocalControlDiscoveryRecord {
  LocalControlDiscoveryRecord(
    protocolName: "ibudo-control",
    schemaVersion: 1,
    appBootID: "boot-1",
    instanceID: "instance-1",
    pid: 42,
    bundleID: "dev.asyl.ibudo",
    socketPath: socketPath,
    startedAt: Date(timeIntervalSince1970: 100),
    capabilities: ["app.ping", "action.run"],
    actions: ["pane.focus_left"]
  )
}

private func expectProbeFailure(
  record: LocalControlDiscoveryRecord,
  ownerUserID: Int = 501,
  fileKind: LocalControlEndpointFileMetadata.Kind = .socket,
  modificationDate: Date = Date(),
  now: Date = Date(),
  alive: Bool = true,
  connect: LocalControlEndpointConnectResult = .compatible(
    localControlDiscoveryRecord(socketPath: "/record.sock")),
  code: LocalControlErrorCode
) {
  let probe = LocalControlDiscoveryProbe(
    environment: [:],
    discoveryRecord: { record },
    fileMetadata: { _ in
      LocalControlEndpointFileMetadata(
        ownerUserID: ownerUserID,
        kind: fileKind,
        modificationDate: modificationDate
      )
    },
    processIsAlive: { _ in alive },
    connect: { _ in connect },
    currentUserID: 501,
    now: { now }
  )

  expectProbeResultFailure(
    probe.probe(requestID: "probe_failure", expectedAppBootID: "boot-1"),
    code: code
  )
}

private func expectProbeResultFailure(
  _ result: LocalControlDiscoveryProbeResult,
  code: LocalControlErrorCode
) {
  switch result {
  case .compatible:
    Issue.record("Expected probe failure \(code.rawValue)")
  case .failure(let response):
    do {
      let json = try decodeJSONObject(response.encoded())
      let error = try #require(json["error"] as? [String: Any])
      expectEqual(error["code"] as? String, code.rawValue)
    } catch {
      Issue.record(error)
    }
  }
}

private struct TestFailure: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}

extension LocalControlDiscoveryRecord {
  fileprivate func with(
    schemaVersion: Int? = nil,
    appBootID: String? = nil,
    pid: Int32? = nil
  ) -> LocalControlDiscoveryRecord {
    LocalControlDiscoveryRecord(
      protocolName: protocolName,
      schemaVersion: schemaVersion ?? self.schemaVersion,
      appBootID: appBootID ?? self.appBootID,
      instanceID: instanceID,
      pid: pid ?? self.pid,
      bundleID: bundleID,
      socketPath: socketPath,
      startedAt: startedAt,
      capabilities: capabilities,
      actions: actions
    )
  }
}
