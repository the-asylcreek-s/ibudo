import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  func testNvimLifecycleRegisterUpdateHeartbeatAndUnregisterMutatesProviderState() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "/workspace/project/Sources/App.swift",
          "buffers": ["/workspace/project/Sources/App.swift", "relative-secret"],
          "rpc_address": "/tmp/ibudo-nvim.sock",
          "capabilities": ["open_file_current_window"],
          "last_seen_at": "2001-01-01T00:16:40Z",
        ],
        requestID: "nvim-register"
      )
    )

    XCTAssertTrue(register.ok)
    XCTAssertEqual(
      register.body?["context_generation"], .number(Double(fixture.identity.contextGeneration)))
    let registered = fixture.nvimProvider(for: paneID)
    XCTAssertEqual(registered.status, .available)
    XCTAssertEqual(registered.instanceID, "nvim-1")
    XCTAssertEqual(registered.workingDirectory, "/workspace/project")
    XCTAssertEqual(registered.currentFilePath, "/workspace/project/Sources/App.swift")
    XCTAssertEqual(registered.bufferFilePaths, ["/workspace/project/Sources/App.swift"])
    XCTAssertEqual(registered.rpcAddress, "/tmp/ibudo-nvim.sock")
    XCTAssertEqual(registered.staleAfter, fixture.now.addingTimeInterval(15).timeIntervalSince1970)

    let contextAfterRegister = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: ["kind": "context.current"],
        requestID: "context-after-register"
      )
    )
    let resolvedAfterRegister = try XCTUnwrap(
      contextAfterRegister.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolvedAfterRegister["cwd_source"], .string("nvim_plugin"))

    let updateGeneration = fixture.identity.contextGeneration
    let update = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.update",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "/workspace/project/Sources/Updated.swift",
          "buffers": ["/workspace/project/Sources/Updated.swift"],
        ],
        requestID: "nvim-update"
      )
    )

    XCTAssertTrue(update.ok)
    XCTAssertGreaterThan(fixture.identity.contextGeneration, updateGeneration)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).currentFilePath,
      "/workspace/project/Sources/Updated.swift"
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )

    let heartbeatGeneration = fixture.identity.contextGeneration
    let heartbeat = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.heartbeat",
        payload: [
          "last_seen_at": "2001-01-01T00:17:10Z"
        ],
        requestID: "nvim-heartbeat"
      )
    )

    XCTAssertTrue(heartbeat.ok)
    XCTAssertEqual(fixture.identity.contextGeneration, heartbeatGeneration)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).lastSeenAt,
      fixture.now
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )

    let staleAddress = fixture.validPaneAddress()
    let unregister = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: staleAddress,
        kind: "tool_context.nvim.unregister",
        requestID: "nvim-unregister"
      )
    )

    XCTAssertTrue(unregister.ok)
    XCTAssertEqual(fixture.nvimProvider(for: paneID).status, .notRegistered)
  }

  func testNvimLifecycleDoesNotAllowHelperFreshnessBeyondFifteenSeconds() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "last_seen_at": "2001-01-01T00:16:40Z",
          "stale_after": 120,
        ],
        requestID: "nvim-register-long-freshness"
      )
    )

    XCTAssertTrue(register.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )

    let heartbeat = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.heartbeat",
        payload: [
          "last_seen_at": "2001-01-01T00:17:10Z",
          "stale_after": 120,
        ],
        requestID: "nvim-heartbeat-long-freshness"
      )
    )

    XCTAssertTrue(heartbeat.ok)
    XCTAssertEqual(fixture.nvimProvider(for: paneID).lastSeenAt, fixture.now)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )
  }

  func testNvimLifecycleIgnoresFutureHelperLastSeenAtForRegisterAndUpdate() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "/workspace/project/Sources/App.swift",
          "last_seen_at": "2001-01-01T00:17:10Z",
        ],
        requestID: "nvim-register-future-last-seen"
      )
    )

    XCTAssertTrue(register.ok)
    XCTAssertEqual(fixture.nvimProvider(for: paneID).lastSeenAt, fixture.now)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )

    let update = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.update",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "/workspace/project/Sources/Updated.swift",
          "last_seen_at": "2001-01-01T00:18:10Z",
        ],
        requestID: "nvim-update-future-last-seen"
      )
    )

    XCTAssertTrue(update.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).currentFilePath, "/workspace/project/Sources/Updated.swift")
    XCTAssertEqual(fixture.nvimProvider(for: paneID).lastSeenAt, fixture.now)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )
  }

  func testNvimHeartbeatIgnoresOldHelperLastSeenAtAndRefreshesProvider() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "last_seen_at": "2001-01-01T00:16:40Z",
          "stale_after": 30,
        ],
        requestID: "nvim-register-before-expired-heartbeat"
      )
    )
    XCTAssertTrue(register.ok)

    let providerBeforeHeartbeat = fixture.nvimProvider(for: paneID)
    let generationBeforeHeartbeat = fixture.identity.contextGeneration

    let heartbeat = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.heartbeat",
        payload: [
          "last_seen_at": "2001-01-01T00:16:00Z",
          "stale_after": 1,
        ],
        requestID: "nvim-expired-heartbeat"
      )
    )

    XCTAssertTrue(heartbeat.ok)
    XCTAssertEqual(fixture.identity.contextGeneration, generationBeforeHeartbeat)
    XCTAssertEqual(fixture.nvimProvider(for: paneID).lastSeenAt, fixture.now)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).staleAfter,
      fixture.now.addingTimeInterval(15).timeIntervalSince1970
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID).workingDirectory, providerBeforeHeartbeat.workingDirectory)

    let current = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: ["kind": "context.current"],
        requestID: "context-after-expired-heartbeat"
      )
    )
    let resolved = try XCTUnwrap(current.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolved["cwd_source"], .string("nvim_plugin"))
  }

  func testNvimRegistrationRejectionsDoNotMutateProviderState() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")
    let originalGeneration = fixture.identity.contextGeneration

    let staleBoot = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: fixture.validPaneAddress().merging(["app_boot_id": "old-boot"]) { _, new in new },
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-stale-boot"
      )
    )
    XCTAssertFalse(staleBoot.ok)
    XCTAssertEqual(staleBoot.error?.diagnosticCode, "app_boot_id_mismatch")

    let wrongPane = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: fixture.validPaneAddress(pane: "pane:missing"),
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-wrong-pane"
      )
    )
    XCTAssertFalse(wrongPane.ok)
    XCTAssertEqual(wrongPane.error?.diagnosticCode, "pane_stale")

    let missingInstance = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim"],
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-missing-instance"
      )
    )
    XCTAssertFalse(missingInstance.ok)
    XCTAssertEqual(missingInstance.error?.diagnosticCode, "nvim_instance_missing")

    let unsupportedSource = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "tests", "instance_id": "nvim-1"],
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-unsupported-source"
      )
    )
    XCTAssertFalse(unsupportedSource.ok)
    XCTAssertEqual(unsupportedSource.error?.diagnosticCode, "unsupported_source_tool")

    fixture.replacePane(
      id: paneID,
      in: "tab-one-a",
      with: PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(hostIntent: SSHHostIntent(rawHost: "prod")),
        fallbackTitle: "ssh prod"
      )
    )
    let sshPane = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-ssh-pane"
      )
    )
    XCTAssertFalse(sshPane.ok)
    XCTAssertEqual(sshPane.error?.diagnosticCode, "nvim_terminal_unavailable")

    XCTAssertEqual(fixture.nvimProvider(for: paneID).status, .notRegistered)
    XCTAssertEqual(fixture.identity.contextGeneration, originalGeneration + 1)
  }

  func testNvimInvalidCWDDoesNotContributeNvimPluginContext() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "relative/project",
          "current_file": "/workspace/project/Sources/App.swift",
          "buffers": ["/workspace/project/Sources/App.swift", "../secret"],
        ],
        requestID: "nvim-invalid-cwd"
      )
    )

    XCTAssertTrue(register.ok)
    let provider = fixture.nvimProvider(for: "pane-one-a-1")
    XCTAssertNil(provider.workingDirectory)
    XCTAssertEqual(provider.currentFilePath, "/workspace/project/Sources/App.swift")
    XCTAssertEqual(provider.bufferFilePaths, ["/workspace/project/Sources/App.swift"])

    let current = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: ["kind": "context.current"],
        requestID: "context-after-invalid-cwd"
      )
    )
    let resolved = try XCTUnwrap(current.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertNotEqual(resolved["cwd_source"], .string("nvim_plugin"))
  }

  func testNvimLifecycleReportsDroppedInvalidCurrentFileAndBuffers() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()

    let register = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "relative-file.swift",
          "buffers": ["/workspace/project/valid.swift", "../secret-buffer.swift"],
        ],
        requestID: "nvim-register-invalid-optional-context"
      )
    )

    XCTAssertTrue(register.ok)
    var provider = fixture.nvimProvider(for: "pane-one-a-1")
    XCTAssertNil(provider.currentFilePath)
    XCTAssertEqual(provider.bufferFilePaths, ["/workspace/project/valid.swift"])
    let registeredTrace = try XCTUnwrap(
      fixture.traceLines.lines.first {
        $0.contains("\"name\":\"terminal.context.nvim.registered\"")
      }
    )
    XCTAssertTrue(
      registeredTrace.contains("\"diagnostic.code\":\"nvim_invalid_current_file_dropped\""))
    XCTAssertTrue(registeredTrace.contains("\"diagnostic.code.1\":\"nvim_invalid_buffer_dropped\""))
    XCTAssertFalse(registeredTrace.contains("relative-file.swift"))
    XCTAssertFalse(registeredTrace.contains("secret-buffer.swift"))

    let update = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.update",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "still-relative.swift",
          "buffers": ["../secret-update.swift", "/workspace/project/updated.swift"],
        ],
        requestID: "nvim-update-invalid-optional-context"
      )
    )

    XCTAssertTrue(update.ok)
    provider = fixture.nvimProvider(for: "pane-one-a-1")
    XCTAssertNil(provider.currentFilePath)
    XCTAssertEqual(provider.bufferFilePaths, ["/workspace/project/updated.swift"])
    let updatedTrace = try XCTUnwrap(
      fixture.traceLines.lines.first {
        $0.contains("\"name\":\"terminal.context.nvim.updated\"")
      }
    )
    XCTAssertTrue(
      updatedTrace.contains("\"diagnostic.code\":\"nvim_invalid_current_file_dropped\""))
    XCTAssertTrue(updatedTrace.contains("\"diagnostic.code.1\":\"nvim_invalid_buffer_dropped\""))
    XCTAssertFalse(updatedTrace.contains("still-relative.swift"))
    XCTAssertFalse(updatedTrace.contains("secret-update.swift"))
  }

  func testNvimRegistrationRequiresCurrentContextGenerationButUnregisterDoesNot() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let staleAddress = fixture.validPaneAddress()

    fixture.recordNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/workspace/project",
        instanceID: "nvim-1"
      ),
      for: "pane-one-a-1"
    )

    let staleRegister = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: staleAddress,
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-stale-register"
      )
    )
    XCTAssertFalse(staleRegister.ok)
    XCTAssertEqual(staleRegister.error?.diagnosticCode, "context_generation_mismatch")

    let staleUpdate = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: staleAddress,
        kind: "tool_context.nvim.update",
        payload: ["cwd": "/workspace/project"],
        requestID: "nvim-stale-update"
      )
    )
    XCTAssertFalse(staleUpdate.ok)
    XCTAssertEqual(staleUpdate.error?.diagnosticCode, "context_generation_mismatch")

    let unregister = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        address: staleAddress,
        kind: "tool_context.nvim.unregister",
        requestID: "nvim-stale-unregister"
      )
    )
    XCTAssertTrue(unregister.ok)
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1").status, .notRegistered)
  }

  func testNvimUnregisterInstanceMismatchDoesNotMutateProviderState() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    fixture.recordNvimProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/workspace/project",
        instanceID: "other-nvim"
      ),
      for: "pane-one-a-1"
    )
    let generation = fixture.identity.contextGeneration

    let unregister = try fixture.response(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.unregister",
        requestID: "nvim-instance-mismatch"
      )
    )

    XCTAssertFalse(unregister.ok)
    XCTAssertEqual(unregister.error?.diagnosticCode, "nvim_instance_mismatch")
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1").instanceID, "other-nvim")
    XCTAssertEqual(fixture.identity.contextGeneration, generation)
  }
}

extension LocalControlEndpointTests {
  private static func nvimRequest(
    fixture: LocalControlEndpointFixture,
    source: [String: Any] = ["kind": "helper", "tool": "nvim", "instance_id": "nvim-1"],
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
