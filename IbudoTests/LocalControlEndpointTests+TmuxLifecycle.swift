import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  func testTmuxLifecycleRegisterUpdateHeartbeatAndUnregisterMutatesIdentityRegistryOnly() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-register"
      )
    )

    XCTAssertTrue(register.ok)
    let registered = try XCTUnwrap(fixture.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(registered.workspaceTabID, "tab-one-a")
    XCTAssertEqual(registered.paneContentID, paneID)
    XCTAssertEqual(registered.socketPath, "/private/tmp/tmux-501/default")
    XCTAssertEqual(registered.socketName, "default")
    XCTAssertEqual(registered.serverPID, 12345)
    XCTAssertEqual(registered.tmuxPaneID, "%3")
    XCTAssertEqual(registered.focusedTerminalProofSource, "tty")
    XCTAssertEqual(registered.focusedTerminalProofValue, "/dev/ttys001")
    XCTAssertEqual(registered.observedAt, fixture.now)
    XCTAssertEqual(fixture.tmuxProvider(for: paneID).status, .notRegistered)

    let update = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.update",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%4",
          "tty": "/dev/ttys002",
        ],
        requestID: "tmux-update"
      )
    )

    XCTAssertTrue(update.ok)
    XCTAssertEqual(fixture.tmuxIdentityHint(for: paneID)?.tmuxPaneID, "%4")
    XCTAssertEqual(fixture.tmuxIdentityHint(for: paneID)?.focusedTerminalProofValue, "/dev/ttys002")

    let heartbeatGeneration = fixture.identity.contextGeneration
    let heartbeat = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.heartbeat",
        requestID: "tmux-heartbeat"
      )
    )

    XCTAssertTrue(heartbeat.ok)
    XCTAssertEqual(fixture.identity.contextGeneration, heartbeatGeneration)
    XCTAssertEqual(fixture.tmuxIdentityHint(for: paneID)?.observedAt, fixture.now)

    let unregister = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.unregister",
        requestID: "tmux-unregister"
      )
    )

    XCTAssertTrue(unregister.ok)
    XCTAssertNil(fixture.tmuxIdentityHint(for: paneID))
  }

  func testTmuxLifecycleExplicitPayloadRecordsIdentityHintWithoutProviderCwd() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "socket_path": "/private/tmp/tmux-501/default",
          "server_pid": 12345,
          "tmux_pane": "%3",
          "client_name": "client-1",
          "client_tty": "/dev/ttys001",
          "pane_tty": "/dev/ttys009",
        ],
        requestID: "tmux-explicit-register"
      )
    )

    XCTAssertTrue(register.ok)
    let registered = try XCTUnwrap(fixture.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(registered.workspaceTabID, "tab-one-a")
    XCTAssertEqual(registered.paneContentID, paneID)
    XCTAssertEqual(registered.socketPath, "/private/tmp/tmux-501/default")
    XCTAssertEqual(registered.socketName, "default")
    XCTAssertEqual(registered.serverPID, 12345)
    XCTAssertEqual(registered.tmuxPaneID, "%3")
    XCTAssertEqual(registered.focusedTerminalProofSource, "pane_tty")
    XCTAssertEqual(registered.focusedTerminalProofValue, "/dev/ttys009")
    XCTAssertEqual(registered.observedAt, fixture.now)
    let provider = fixture.tmuxProvider(for: paneID)
    XCTAssertEqual(provider.status, .notRegistered)
    XCTAssertNil(provider.activePaneCWD)
  }

  func testTmuxRecoveryRegistrationRecordsRealTransitionSequenceOnlyAfterCurrentRouteAcceptance()
    throws
  {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let epoch = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    var payload: [String: Any] = [
      "socket_path": "/private/tmp/tmux-501/default",
      "server_pid": 12345,
      "tmux_pane": "%3",
      "client_name": "client-1",
      "client_tty": "/dev/ttys001",
      "pane_tty": "/dev/ttys009",
    ]
    payload["recovery"] = [
      "reason": "endpoint_unavailable",
      "attempt": 2,
      "binding_epoch": epoch,
      "was_suspended": true,
    ]

    let accepted = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: payload,
        requestID: "tmux-recovery-current"
      )
    )

    XCTAssertTrue(accepted.ok)
    let joined = fixture.traceLines.lines.joined(separator: "\n")
    XCTAssertTrue(joined.contains(#""name":"terminal.context.tmux.recovery_started""#))
    XCTAssertTrue(joined.contains(#""name":"terminal.context.tmux.recovery_suspended""#))
    XCTAssertTrue(joined.contains(#""name":"terminal.context.tmux.rebound""#))
    XCTAssertTrue(joined.contains(#""binding.epoch":"\#(epoch)""#))
    XCTAssertFalse(joined.contains("/private/tmp/tmux-501/default"))

    var staleAddress = fixture.validPaneAddress()
    staleAddress["app_boot_id"] = "old-boot"
    let stale = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        address: staleAddress,
        kind: "tool_context.tmux.register",
        payload: payload,
        requestID: "tmux-recovery-old-boot"
      )
    )

    XCTAssertFalse(stale.ok)
    XCTAssertFalse(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.rebound""#)
          && $0.contains(#""request.id":"tmux-recovery-old-boot""#)
      }
    )
    let failed = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": "other-process"],
        kind: "tool_context.tmux.register",
        payload: payload,
        requestID: "tmux-recovery-failed"
      )
    )
    XCTAssertFalse(failed.ok)
    XCTAssertTrue(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.recovery_failed""#)
          && $0.contains(#""request.id":"tmux-recovery-failed""#)
      }
    )
    XCTAssertFalse(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.rebound""#)
          && $0.contains(#""request.id":"tmux-recovery-failed""#)
      }
    )
  }

  func testTmuxLifecycleAcceptsRepeatedSameInstanceRegisterAndUpdate() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")
    let payload: [String: Any] = [
      "tmux": "/private/tmp/tmux-501/default,12345,0",
      "tmux_pane": "%3",
      "tty": "/dev/ttys001",
    ]

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: payload,
        requestID: "tmux-register"
      )
    )
    let repeatedRegister = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: payload,
        requestID: "tmux-register-repeat"
      )
    )
    let repeatedUpdate = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.update",
        payload: payload,
        requestID: "tmux-update-repeat"
      )
    )

    XCTAssertTrue(register.ok)
    XCTAssertTrue(repeatedRegister.ok)
    XCTAssertTrue(repeatedUpdate.ok)
    XCTAssertEqual(fixture.tmuxIdentityHint(for: paneID)?.tmuxPaneID, "%3")
  }

  func testTmuxLifecycleRejectsWrongInstanceRegisterWithoutMutatingIdentity() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")
    let initialInstanceID = "tmux-1421909ec6a782a755e522265332fbf6c1c6fc56b27ae0d123dac4ff149de196"
    let changedInstanceID = "tmux-3d6493578dd6db69cc528597b57e10da7dad792526b1eb8259ed92b796e09739"
    let initialPayload: [String: Any] = [
      "tmux": "/private/tmp/tmux-501/default,12345,0",
      "tmux_pane": "%3",
      "tty": "/dev/ttys001",
    ]
    let wrongInstancePayload: [String: Any] = [
      "tmux": "/private/tmp/tmux-501/other,54321,0",
      "tmux_pane": "%9",
      "tty": "/dev/ttys009",
    ]

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": initialInstanceID],
        kind: "tool_context.tmux.register",
        payload: initialPayload,
        requestID: "tmux-register"
      )
    )
    let wrongRegister = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": changedInstanceID],
        kind: "tool_context.tmux.register",
        payload: wrongInstancePayload,
        requestID: "tmux-register-wrong-instance"
      )
    )

    XCTAssertTrue(register.ok)
    XCTAssertFalse(wrongRegister.ok)
    XCTAssertEqual(wrongRegister.error?.diagnosticCode, "tmux_instance_mismatch")
    XCTAssertTrue(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.registered""#)
          && $0.contains(#""request.id":"tmux-register-wrong-instance""#)
          && $0.contains(#""diagnostic.code":"tmux_instance_mismatch""#)
      }
    )
    let identity = try XCTUnwrap(fixture.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(identity.socketPath, "/private/tmp/tmux-501/default")
    XCTAssertEqual(identity.tmuxPaneID, "%3")
    XCTAssertEqual(identity.focusedTerminalProofValue, "/dev/ttys001")
  }

  func testTmuxUpdateReplacesPaneIdentityForChangedHelperInstance() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")
    let initialInstanceID = "tmux-1421909ec6a782a755e522265332fbf6c1c6fc56b27ae0d123dac4ff149de196"
    let changedInstanceID = "tmux-3d6493578dd6db69cc528597b57e10da7dad792526b1eb8259ed92b796e09739"

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": initialInstanceID],
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-register-before-changed-instance-update"
      )
    )
    XCTAssertTrue(register.ok)

    let update = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": changedInstanceID],
        kind: "tool_context.tmux.update",
        payload: [
          "tmux": "/private/tmp/tmux-501/other,54321,0",
          "tmux_pane": "%9",
          "tty": "/dev/ttys009",
        ],
        requestID: "tmux-update-changed-instance"
      )
    )

    XCTAssertTrue(update.ok)
    let updated = try XCTUnwrap(fixture.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(updated.socketPath, "/private/tmp/tmux-501/other")
    XCTAssertEqual(updated.tmuxPaneID, "%9")
    XCTAssertEqual(updated.focusedTerminalProofValue, "/dev/ttys009")

    let staleHeartbeat = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": initialInstanceID],
        kind: "tool_context.tmux.heartbeat",
        requestID: "tmux-stale-heartbeat-after-changed-instance-update"
      )
    )
    XCTAssertFalse(staleHeartbeat.ok)
    XCTAssertEqual(staleHeartbeat.error?.diagnosticCode, "tmux_instance_mismatch")
    XCTAssertTrue(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.heartbeat""#)
          && $0.contains(#""request.id":"tmux-stale-heartbeat-after-changed-instance-update""#)
          && $0.contains(#""diagnostic.code":"tmux_instance_mismatch""#)
      }
    )

    let staleUnregister = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": initialInstanceID],
        kind: "tool_context.tmux.unregister",
        requestID: "tmux-stale-unregister-after-changed-instance-update"
      )
    )
    XCTAssertFalse(staleUnregister.ok)
    XCTAssertEqual(staleUnregister.error?.diagnosticCode, "tmux_instance_mismatch")
    XCTAssertTrue(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.unregistered""#)
          && $0.contains(#""request.id":"tmux-stale-unregister-after-changed-instance-update""#)
          && $0.contains(#""diagnostic.code":"tmux_instance_mismatch""#)
      }
    )
    XCTAssertNotNil(fixture.tmuxIdentityHint(for: paneID))

    let freshHeartbeat = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": changedInstanceID],
        kind: "tool_context.tmux.heartbeat",
        requestID: "tmux-fresh-heartbeat-after-changed-instance-update"
      )
    )
    XCTAssertTrue(freshHeartbeat.ok)
  }

  func testTmuxUpdateReplacesPaneIdentityForSameHelperInstance() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-register-before-update"
      )
    )
    XCTAssertTrue(register.ok)

    let update = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.update",
        payload: [
          "tmux": "/private/tmp/tmux-501/other,54321,0",
          "tmux_pane": "%9",
          "tty": "/dev/ttys009",
        ],
        requestID: "tmux-update-same-instance"
      )
    )

    XCTAssertTrue(update.ok)
    let updated = try XCTUnwrap(fixture.tmuxIdentityHint(for: paneID))
    XCTAssertEqual(updated.socketPath, "/private/tmp/tmux-501/other")
    XCTAssertEqual(updated.tmuxPaneID, "%9")
    XCTAssertEqual(updated.focusedTerminalProofSource, "tty")
    XCTAssertEqual(updated.focusedTerminalProofValue, "/dev/ttys009")

    let heartbeat = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.heartbeat",
        requestID: "tmux-heartbeat-after-update"
      )
    )
    XCTAssertTrue(heartbeat.ok)
  }

  func testTmuxLifecycleRejectsWrongInstanceAndNonLocalTerminalTargets() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-register-before-mismatch"
      )
    )
    XCTAssertTrue(register.ok)

    let mismatchedHeartbeat = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tmux", "instance_id": "other-tmux"],
        kind: "tool_context.tmux.heartbeat",
        requestID: "tmux-heartbeat-mismatch"
      )
    )
    XCTAssertFalse(mismatchedHeartbeat.ok)
    XCTAssertEqual(mismatchedHeartbeat.error?.diagnosticCode, "tmux_instance_mismatch")
    XCTAssertNotNil(fixture.tmuxIdentityHint(for: paneID))

    fixture.replacePane(
      id: paneID,
      in: "tab-one-a",
      with: PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
        fallbackTitle: "ssh prod"
      )
    )
    let sshPane = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-ssh-pane"
      )
    )
    XCTAssertFalse(sshPane.ok)
    XCTAssertEqual(sshPane.error?.diagnosticCode, "tmux_terminal_unavailable")
  }

  func testTmuxLifecycleRejectsMalformedTmuxEnvironmentWithoutMutatingIdentity() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let malformed = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,0,extra",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-malformed-extra-field"
      )
    )

    XCTAssertFalse(malformed.ok)
    XCTAssertEqual(malformed.error?.diagnosticCode, "tmux_identity_malformed")
    XCTAssertTrue(
      fixture.traceLines.lines.contains {
        $0.contains(#""name":"terminal.context.tmux.registered""#)
          && $0.contains(#""request.id":"tmux-malformed-extra-field""#)
          && $0.contains(#""diagnostic.code":"tmux_identity_malformed""#)
      }
    )
    XCTAssertNil(fixture.tmuxIdentityHint(for: paneID))

    let malformedSession = try fixture.response(
      from: endpoint,
      request: Self.tmuxRequest(
        fixture: fixture,
        kind: "tool_context.tmux.register",
        payload: [
          "tmux": "/private/tmp/tmux-501/default,12345,garbage",
          "tmux_pane": "%3",
          "tty": "/dev/ttys001",
        ],
        requestID: "tmux-malformed-session-field"
      )
    )

    XCTAssertFalse(malformedSession.ok)
    XCTAssertEqual(malformedSession.error?.diagnosticCode, "tmux_identity_malformed")
    XCTAssertNil(fixture.tmuxIdentityHint(for: paneID))
  }

}

extension LocalControlEndpointTests {
  private static func tmuxRequest(
    fixture: LocalControlEndpointFixture,
    source: [String: Any] = ["kind": "helper", "tool": "tmux", "instance_id": "tmux-1"],
    address: [String: Any]? = nil,
    kind: String,
    payload: [String: Any]? = nil,
    requestID: String
  ) -> [String: Any] {
    var intent: [String: Any] = ["kind": kind]
    if let payload {
      intent["payload"] = payload
    }
    return request(
      source: source,
      address: address ?? fixture.validPaneAddress(),
      intent: intent,
      requestID: requestID
    )
  }

}
