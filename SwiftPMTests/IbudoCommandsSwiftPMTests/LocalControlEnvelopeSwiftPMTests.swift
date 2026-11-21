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
            "capabilities": [
              "open_file_current_window",
              "open_file_vertical_split"
            ],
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
  expectEqual(
    registration.capabilities,
    [.openFileInCurrentWindow, .openFileInVerticalSplit]
  )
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

@Test func localControlRejectsNvimMovementCapabilities() throws {
  let error = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_nvim_movement_capability",
      "source": { "kind": "helper", "tool": "nvim", "version": "0.1.0", "instance_id": "nvim-1" },
      "intent": {
        "kind": "tool_context.nvim.register",
        "payload": { "capabilities": ["tool.nvim.try_move"] }
      }
    }
    """)

  expectEqual(error.code, .invalidJSON)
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
