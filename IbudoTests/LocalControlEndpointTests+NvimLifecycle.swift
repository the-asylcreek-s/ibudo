import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  func testNvimLifecycleRegistersIndependentExplicitTmuxSurfaces() async throws {
    let fixture = LocalControlEndpointFixture()
    fixture.setExistingTmuxPanes(["%3", "%7"])
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let tmuxRegistration = try await fixture.responseAsync(
      from: endpoint,
      request: Self.request(
        source: ["kind": "helper", "tool": "tmux", "instance_id": "tmux-1"],
        address: fixture.validPaneAddress(),
        intent: [
          "kind": "tool_context.tmux.register",
          "payload": Self.tmuxIdentityPayload(pane: "%3"),
        ],
        requestID: "tmux-route-register"
      )
    )
    XCTAssertTrue(tmuxRegistration.ok)

    let registerThree = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-3"],
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/three",
          "tmux_identity": Self.tmuxIdentityPayload(pane: "%3"),
        ],
        requestID: "nvim-register-three"
      )
    )
    XCTAssertTrue(registerThree.ok)

    let registerSeven = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-7"],
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/seven",
          "tmux_identity": Self.tmuxIdentityPayload(pane: "%7"),
        ],
        requestID: "nvim-register-seven"
      )
    )

    XCTAssertTrue(registerSeven.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID, surfaceIdentity: Self.nvimSurface("%3")).instanceID,
      "nvim-3"
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: paneID, surfaceIdentity: Self.nvimSurface("%7")).instanceID,
      "nvim-7"
    )
  }

  func testNvimLifecycleHeartbeatsAndUnregistersOnlyTheExactTmuxSurface() async throws {
    let fixture = LocalControlEndpointFixture()
    fixture.setExistingTmuxPanes(["%3", "%7"])
    let endpoint = fixture.endpoint()
    try await Self.registerTmuxRoute(fixture: fixture, endpoint: endpoint)
    try await Self.registerNvimSurface(
      "%3", instanceID: "nvim-3", fixture: fixture, endpoint: endpoint)
    try await Self.registerNvimSurface(
      "%7", instanceID: "nvim-7", fixture: fixture, endpoint: endpoint)

    let updateSeven = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-7"],
        kind: "tool_context.nvim.update",
        payload: [
          "current_file": "/workspace/7/updated.swift",
          "tmux_identity": Self.tmuxIdentityPayload(pane: "%7"),
        ],
        requestID: "update-seven"
      )
    )
    XCTAssertTrue(updateSeven.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: Self.nvimSurface("%7"))
        .currentFilePath,
      "/workspace/7/updated.swift"
    )

    let heartbeat = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-3"],
        kind: "tool_context.nvim.heartbeat",
        payload: ["tmux_identity": Self.tmuxIdentityPayload(pane: "%3")],
        requestID: "heartbeat-three"
      )
    )
    XCTAssertTrue(heartbeat.ok)

    let wrongSurfaceHeartbeat = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-3"],
        kind: "tool_context.nvim.heartbeat",
        payload: ["tmux_identity": Self.tmuxIdentityPayload(pane: "%7")],
        requestID: "heartbeat-three-as-seven"
      )
    )
    XCTAssertFalse(wrongSurfaceHeartbeat.ok)
    XCTAssertEqual(wrongSurfaceHeartbeat.error?.diagnosticCode, "nvim_instance_mismatch")

    let unregister = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-3"],
        kind: "tool_context.nvim.unregister",
        payload: ["tmux_identity": Self.tmuxIdentityPayload(pane: "%3")],
        requestID: "unregister-three"
      )
    )

    XCTAssertTrue(unregister.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: Self.nvimSurface("%3"))
        .status,
      .notRegistered
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: Self.nvimSurface("%7"))
        .instanceID,
      "nvim-7"
    )
  }

  func testNvimLifecycleExplicitRegistrationReplacesOnlyTheSameTmuxSurface() async throws {
    let fixture = LocalControlEndpointFixture()
    fixture.setExistingTmuxPanes(["%3", "%7"])
    let endpoint = fixture.endpoint()
    try await Self.registerTmuxRoute(fixture: fixture, endpoint: endpoint)
    try await Self.registerNvimSurface(
      "%3", instanceID: "nvim-old", fixture: fixture, endpoint: endpoint)
    try await Self.registerNvimSurface(
      "%7", instanceID: "nvim-seven", fixture: fixture, endpoint: endpoint)
    try await Self.registerNvimSurface(
      "%3", instanceID: "nvim-new", fixture: fixture, endpoint: endpoint)

    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: Self.nvimSurface("%3"))
        .instanceID,
      "nvim-new"
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: Self.nvimSurface("%7"))
        .instanceID,
      "nvim-seven"
    )

    let lateHeartbeat = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-old"],
        kind: "tool_context.nvim.heartbeat",
        payload: ["tmux_identity": Self.tmuxIdentityPayload(pane: "%3")],
        requestID: "late-old-heartbeat"
      )
    )
    XCTAssertFalse(lateHeartbeat.ok)
    XCTAssertEqual(lateHeartbeat.error?.diagnosticCode, "nvim_instance_mismatch")
  }

  func testNvimLifecycleRejectsMismatchedTmuxOwnershipWithoutMutation() async throws {
    let fixture = LocalControlEndpointFixture()
    fixture.setExistingTmuxPanes(["%3"])
    let endpoint = fixture.endpoint()
    try await Self.registerTmuxRoute(fixture: fixture, endpoint: endpoint)
    try await Self.registerNvimSurface(
      "%3", instanceID: "nvim-owner", fixture: fixture, endpoint: endpoint)
    let providerGeneration = fixture.providerGeneration()
    let contextGeneration = fixture.identity.contextGeneration

    let cases: [(String, [String: Any], String)] = [
      (
        "wrong-server",
        Self.tmuxIdentityPayload(pane: "%3", serverPID: 54321),
        "nvim_tmux_server_mismatch"
      ),
      (
        "wrong-proof",
        Self.tmuxIdentityPayload(pane: "%3", paneTTY: "/dev/ttys999"),
        "nvim_tmux_proof_mismatch"
      ),
      (
        "missing-pane",
        Self.tmuxIdentityPayload(pane: "%7"),
        "nvim_tmux_pane_missing"
      ),
    ]

    for (name, tmuxIdentity, diagnosticCode) in cases {
      let response = try await fixture.responseAsync(
        from: endpoint,
        request: Self.nvimRequest(
          fixture: fixture,
          source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-rejected"],
          kind: "tool_context.nvim.register",
          payload: [
            "cwd": "/workspace/rejected",
            "tmux_identity": tmuxIdentity,
          ],
          requestID: name
        )
      )
      XCTAssertFalse(response.ok, name)
      XCTAssertEqual(response.error?.diagnosticCode, diagnosticCode, name)
    }

    XCTAssertEqual(fixture.providerGeneration(), providerGeneration)
    XCTAssertEqual(fixture.identity.contextGeneration, contextGeneration)
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: Self.nvimSurface("%3"))
        .instanceID,
      "nvim-owner"
    )
  }

  func testNvimIdentitylessLifecycleRemainsLocalAcrossTmuxRouteChanges() async throws {
    let fixture = LocalControlEndpointFixture()
    fixture.setExistingTmuxPanes(["%3"])
    var paneProbeCount = 0
    let endpoint = fixture.endpoint(
      nvimTmuxPaneProbe: { _, _ in
        paneProbeCount += 1
        return nil
      }
    )

    let localRegister = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "local-nvim"],
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/local-before-tmux"],
        requestID: "local-register-before-tmux"
      )
    )
    XCTAssertTrue(localRegister.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: .local).instanceID,
      "local-nvim"
    )
    XCTAssertEqual(paneProbeCount, 0)

    try await Self.registerTmuxRoute(fixture: fixture, endpoint: endpoint)

    let localReregister = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "local-nvim"],
        kind: "tool_context.nvim.register",
        payload: ["cwd": "/workspace/local-during-tmux"],
        requestID: "local-reregister-during-tmux"
      )
    )
    XCTAssertTrue(localReregister.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: .local).workingDirectory,
      "/workspace/local-during-tmux"
    )
    XCTAssertEqual(paneProbeCount, 0)

    try await Self.registerNvimSurface(
      "%3", instanceID: "nested-nvim", fixture: fixture, endpoint: endpoint)

    let localUpdate = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "local-nvim"],
        kind: "tool_context.nvim.update",
        payload: ["cwd": "/workspace/local-with-nested-nvim"],
        requestID: "local-update-with-nested-nvim"
      )
    )
    XCTAssertTrue(localUpdate.ok)

    let localHeartbeat = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "local-nvim"],
        kind: "tool_context.nvim.heartbeat",
        requestID: "local-heartbeat-with-nested-nvim"
      )
    )
    XCTAssertTrue(localHeartbeat.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: .local).instanceID,
      "local-nvim"
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: Self.nvimSurface("%3"))
        .instanceID,
      "nested-nvim"
    )
    XCTAssertEqual(paneProbeCount, 1)

    let unregisterRoute = try await fixture.responseAsync(
      from: endpoint,
      request: Self.request(
        source: ["kind": "helper", "tool": "tmux", "instance_id": "tmux-1"],
        address: fixture.validPaneAddress(),
        intent: ["kind": "tool_context.tmux.unregister"],
        requestID: "tmux-route-unregister"
      )
    )
    XCTAssertTrue(unregisterRoute.ok)

    let localUnregister = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "local-nvim"],
        kind: "tool_context.nvim.unregister",
        requestID: "local-unregister-after-tmux"
      )
    )
    XCTAssertTrue(localUnregister.ok)
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: .local).status,
      .notRegistered
    )
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: Self.nvimSurface("%3"))
        .instanceID,
      "nested-nvim"
    )
    XCTAssertEqual(paneProbeCount, 1)
  }

  func testNvimLifecycleRegisterUpdateHeartbeatAndUnregisterMutatesProviderState() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/project",
          "current_file": "/workspace/project/Sources/App.swift",
          "buffers": ["/workspace/project/Sources/App.swift", "relative-secret"],
          "rpc_address": "/tmp/ibudo-nvim.sock",
          "capabilities": [
            "open_file_current_window"
          ],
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
    XCTAssertEqual(registered.nvimCapabilities, [.openFileInCurrentWindow])
    XCTAssertEqual(registered.staleAfter, fixture.now.addingTimeInterval(15).timeIntervalSince1970)

    let contextAfterRegister = try await fixture.responseAsync(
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
    let update = try await fixture.responseAsync(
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
    let heartbeat = try await fixture.responseAsync(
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
    let unregister = try await fixture.responseAsync(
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

  func testNvimLifecycleDoesNotAllowHelperFreshnessBeyondFifteenSeconds() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try await fixture.responseAsync(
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

    let heartbeat = try await fixture.responseAsync(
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

  func testNvimLifecycleIgnoresFutureHelperLastSeenAtForRegisterAndUpdate() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try await fixture.responseAsync(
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

    let update = try await fixture.responseAsync(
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

  func testNvimHeartbeatIgnoresOldHelperLastSeenAtAndRefreshesProvider() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")

    let register = try await fixture.responseAsync(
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

    let heartbeat = try await fixture.responseAsync(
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

    let current = try await fixture.responseAsync(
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

  func testNvimRegistrationRejectionsDoNotMutateProviderState() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let paneID = PaneContentID("pane-one-a-1")
    let originalGeneration = fixture.identity.contextGeneration

    let staleBoot = try await fixture.responseAsync(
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

    let wrongPane = try await fixture.responseAsync(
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

    let missingInstance = try await fixture.responseAsync(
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

    let unsupportedSource = try await fixture.responseAsync(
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
        sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
        fallbackTitle: "ssh prod"
      )
    )
    let sshPane = try await fixture.responseAsync(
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

  func testNvimInvalidCWDDoesNotContributeNvimPluginContext() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()

    let register = try await fixture.responseAsync(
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

    let current = try await fixture.responseAsync(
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

  func testNvimLifecycleReportsDroppedInvalidCurrentFileAndBuffers() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()

    let register = try await fixture.responseAsync(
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

    let update = try await fixture.responseAsync(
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

  func testNvimRegistrationRequiresCurrentContextGenerationButUnregisterDoesNot() async throws {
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

    let staleRegister = try await fixture.responseAsync(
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

    let staleUpdate = try await fixture.responseAsync(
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

    let unregister = try await fixture.responseAsync(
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

  func testNvimUnregisterInstanceMismatchDoesNotMutateProviderState() async throws {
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

    let unregister = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        kind: "tool_context.nvim.unregister",
        requestID: "nvim-instance-mismatch"
      )
    )

    XCTAssertFalse(unregister.ok)
    XCTAssertEqual(unregister.error?.diagnosticCode, "nvim_instance_mismatch")
    XCTAssertEqual(
      fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: .local).instanceID,
      "other-nvim"
    )
    XCTAssertEqual(fixture.identity.contextGeneration, generation)
  }
}

extension LocalControlEndpointTests {
  static func tmuxIdentityPayload(
    pane: String,
    serverPID: Int = 12345,
    paneTTY: String = "/dev/ttys001"
  ) -> [String: Any] {
    [
      "socket_path": "/private/tmp/tmux-501/default",
      "server_pid": serverPID,
      "tmux_pane": pane,
      "client_name": "client-1",
      "client_tty": "/dev/ttys001",
      "pane_tty": paneTTY,
    ]
  }

  static func registerTmuxRoute(
    fixture: LocalControlEndpointFixture,
    endpoint: LocalControlEndpoint
  ) async throws {
    let response = try await fixture.responseAsync(
      from: endpoint,
      request: request(
        source: ["kind": "helper", "tool": "tmux", "instance_id": "tmux-1"],
        address: fixture.validPaneAddress(),
        intent: [
          "kind": "tool_context.tmux.register",
          "payload": tmuxIdentityPayload(pane: "%3"),
        ],
        requestID: "tmux-route-register"
      )
    )
    XCTAssertTrue(response.ok)
  }

  static func registerNvimSurface(
    _ pane: String,
    instanceID: String,
    fixture: LocalControlEndpointFixture,
    endpoint: LocalControlEndpoint
  ) async throws {
    let response = try await fixture.responseAsync(
      from: endpoint,
      request: nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": instanceID],
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/\(pane.dropFirst())",
          "tmux_identity": tmuxIdentityPayload(pane: pane),
        ],
        requestID: "register-\(instanceID)"
      )
    )
    XCTAssertTrue(response.ok)
  }

  static func nvimSurface(_ pane: String) -> NvimTerminalSurfaceIdentity {
    .tmux(
      NvimTmuxTerminalSurfaceIdentity(
        socketPath: "/private/tmp/tmux-501/default",
        serverPID: 12345,
        tmuxPaneID: pane
      )
    )
  }

  static func nvimRequest(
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
