import Foundation
import IbudoCore
import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  func testNvimTmuxPaneProbeQueriesAndValidatesServerPIDWithPaneID() async throws {
    let runner = NvimTmuxPaneProbeRunner(output: "12345|%3\n")
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let identity = NvimTmuxTerminalSurfaceIdentity(
      socketPath: "/private/tmp/tmux-501/default",
      serverPID: 12345,
      tmuxPaneID: "%3"
    )

    let failure = await runtime.nvimTmuxPaneValidationFailure(identity, for: paneID)
    XCTAssertNil(failure)
    let requests = await runner.requests()
    let request = try XCTUnwrap(requests.only)
    XCTAssertEqual(
      request.argv,
      [
        "-S", "/private/tmp/tmux-501/default",
        "display-message", "-p", "-t", "%3", "#{pid}|#{pane_id}",
      ]
    )
    XCTAssertEqual(request.timeout, 0.75)
  }

  func testNvimTmuxPaneProbeRejectsWrongPIDAndUnsafeOutput() async throws {
    let runner = NvimTmuxPaneProbeRunner(output: "54321|%3\n")
    let runtime = try RuntimeLaunchBootstrapTests.runtime(tmuxCommandRunner: runner)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    let identity = NvimTmuxTerminalSurfaceIdentity(
      socketPath: "/private/tmp/tmux-501/default",
      serverPID: 12345,
      tmuxPaneID: "%3"
    )
    let rejectedOutputs = [
      "54321|%3\n",
      "not-a-pid|%3\n",
      String(repeating: "1", count: LocalControlNvimTmuxPaneProbe.maximumOutputByteCount + 1),
      "12345|%3\u{1F}\n",
      "12345|%7\n",
    ]

    for output in rejectedOutputs {
      await runner.setOutput(output)
      let failure = await runtime.nvimTmuxPaneValidationFailure(identity, for: paneID)
      XCTAssertNotNil(failure, "unexpectedly accepted \(String(reflecting: output))")
    }
  }

  func testNvimRegistrationRejectsWrongLiveServerPIDWithoutMutation() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint(
      nvimTmuxPaneProbe: { identity, _ in
        LocalControlNvimTmuxPaneProbe.validationFailure("54321|%3\n", identity: identity)
      }
    )
    try await Self.registerTmuxRoute(fixture: fixture, endpoint: endpoint)
    let providerGeneration = fixture.providerGeneration()
    let contextGeneration = fixture.identity.contextGeneration

    let response = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-wrong-live-pid"],
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/rejected",
          "tmux_identity": Self.tmuxIdentityPayload(pane: "%3"),
        ],
        requestID: "nvim-wrong-live-server-pid"
      )
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.diagnosticCode, "nvim_tmux_server_mismatch")
    XCTAssertEqual(fixture.providerGeneration(), providerGeneration)
    XCTAssertEqual(fixture.identity.contextGeneration, contextGeneration)
    XCTAssertEqual(
      fixture.nvimProvider(
        for: "pane-one-a-1",
        surfaceIdentity: Self.nvimSurface("%3")
      ).status,
      .notRegistered
    )
  }

  func testNvimExplicitValidationYieldsAndRejectsRouteChangeBeforeMutation() async throws {
    let fixture = LocalControlEndpointFixture()
    let gate = NvimTmuxPaneProbeGate()
    let endpoint = fixture.endpoint(
      nvimTmuxPaneProbe: { identity, _ in
        await gate.probe(identity)
      }
    )
    try await Self.registerTmuxRoute(fixture: fixture, endpoint: endpoint)

    let registration = Task { @MainActor in
      try await fixture.responseAsync(
        from: endpoint,
        request: Self.nvimRequest(
          fixture: fixture,
          source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-racing"],
          kind: "tool_context.nvim.register",
          payload: [
            "cwd": "/workspace/racing",
            "tmux_identity": Self.tmuxIdentityPayload(pane: "%3"),
          ],
          requestID: "nvim-register-racing"
        )
      )
    }

    await gate.waitForEntry()
    let unregisterRoute = try await fixture.responseAsync(
      from: endpoint,
      request: Self.request(
        source: ["kind": "helper", "tool": "tmux", "instance_id": "tmux-1"],
        address: fixture.validPaneAddress(),
        intent: ["kind": "tool_context.tmux.unregister"],
        requestID: "tmux-route-unregister-during-probe"
      )
    )
    XCTAssertTrue(unregisterRoute.ok)
    let providerGeneration = fixture.providerGeneration()
    let contextGeneration = fixture.identity.contextGeneration

    await gate.resolve(nil)
    let response = try await registration.value

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.diagnosticCode, "nvim_tmux_route_unavailable")
    XCTAssertEqual(fixture.providerGeneration(), providerGeneration)
    XCTAssertEqual(fixture.identity.contextGeneration, contextGeneration)
    XCTAssertEqual(
      fixture.nvimProvider(
        for: "pane-one-a-1",
        surfaceIdentity: Self.nvimSurface("%3")
      ).status,
      .notRegistered
    )
  }

  func testNvimRegistrationRejectsContextGenerationChangeDuringTmuxProbe() async throws {
    let fixture = LocalControlEndpointFixture()
    let gate = NvimTmuxPaneProbeGate()
    let endpoint = fixture.endpoint(
      nvimTmuxPaneProbe: { identity, _ in
        await gate.probe(identity)
      }
    )
    try await Self.registerTmuxRoute(fixture: fixture, endpoint: endpoint)
    let request = Self.nvimRequest(
      fixture: fixture,
      source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-racing"],
      kind: "tool_context.nvim.register",
      payload: [
        "cwd": "/workspace/racing",
        "tmux_identity": Self.tmuxIdentityPayload(pane: "%3"),
      ],
      requestID: "nvim-register-context-racing"
    )

    let registration = Task { @MainActor in
      try await fixture.responseAsync(from: endpoint, request: request)
    }

    await gate.waitForEntry()
    fixture.identity.recordContextMutation(from: fixture.workspaceStore)
    let providerGeneration = fixture.providerGeneration()
    let contextGeneration = fixture.identity.contextGeneration

    await gate.resolve(nil)
    let response = try await registration.value

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.diagnosticCode, "context_generation_mismatch")
    XCTAssertEqual(fixture.providerGeneration(), providerGeneration)
    XCTAssertEqual(fixture.identity.contextGeneration, contextGeneration)
    XCTAssertEqual(
      fixture.nvimProvider(
        for: "pane-one-a-1",
        surfaceIdentity: Self.nvimSurface("%3")
      ).status,
      .notRegistered
    )
  }

  func testNvimUpdateRejectsMissingPaneAfterTmuxProbe() async throws {
    let fixture = LocalControlEndpointFixture()
    fixture.setExistingTmuxPanes(["%3"])
    let setupEndpoint = fixture.endpoint()
    try await Self.registerTmuxRoute(fixture: fixture, endpoint: setupEndpoint)
    try await Self.registerNvimSurface(
      "%3", instanceID: "nvim-racing", fixture: fixture, endpoint: setupEndpoint)
    let gate = NvimTmuxPaneProbeGate()
    let endpoint = fixture.endpoint(
      nvimTmuxPaneProbe: { identity, _ in
        await gate.probe(identity)
      }
    )
    let request = Self.nvimRequest(
      fixture: fixture,
      source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-racing"],
      kind: "tool_context.nvim.update",
      payload: [
        "cwd": "/workspace/racing-updated",
        "tmux_identity": Self.tmuxIdentityPayload(pane: "%3"),
      ],
      requestID: "nvim-update-pane-racing"
    )

    let update = Task { @MainActor in
      try await fixture.responseAsync(from: endpoint, request: request)
    }

    await gate.waitForEntry()
    let workspace = try XCTUnwrap(
      fixture.workspaceStore.workspaces.first(where: { $0.id == "base" }))
    _ = workspace.tabStore.replacePaneContent(
      "pane-one-a-1",
      with: PaneContentRecord(
        id: "replacement-pane",
        displayIndex: 1,
        kind: .terminal,
        terminalContext: TerminalPaneContext(requestedCWD: "/workspace/replacement"),
        fallbackTitle: "Replacement"
      ),
      in: "tab-one-a"
    )
    let providerGeneration = fixture.providerGeneration()
    let contextGeneration = fixture.identity.contextGeneration
    let provider = fixture.nvimProvider(
      for: "pane-one-a-1",
      surfaceIdentity: Self.nvimSurface("%3")
    )

    await gate.resolve(nil)
    let response = try await update.value

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.diagnosticCode, "pane_stale")
    XCTAssertEqual(fixture.providerGeneration(), providerGeneration)
    XCTAssertEqual(fixture.identity.contextGeneration, contextGeneration)
    XCTAssertEqual(
      fixture.nvimProvider(
        for: "pane-one-a-1",
        surfaceIdentity: Self.nvimSurface("%3")
      ),
      provider
    )
  }

  func testNvimHeartbeatRejectsSSHPaneAfterTmuxProbe() async throws {
    let fixture = LocalControlEndpointFixture()
    fixture.setExistingTmuxPanes(["%3"])
    let setupEndpoint = fixture.endpoint()
    try await Self.registerTmuxRoute(fixture: fixture, endpoint: setupEndpoint)
    try await Self.registerNvimSurface(
      "%3", instanceID: "nvim-racing", fixture: fixture, endpoint: setupEndpoint)
    let gate = NvimTmuxPaneProbeGate()
    let endpoint = fixture.endpoint(
      nvimTmuxPaneProbe: { identity, _ in
        await gate.probe(identity)
      }
    )
    let request = Self.nvimRequest(
      fixture: fixture,
      source: ["kind": "helper", "tool": "nvim", "instance_id": "nvim-racing"],
      kind: "tool_context.nvim.heartbeat",
      payload: ["tmux_identity": Self.tmuxIdentityPayload(pane: "%3")],
      requestID: "nvim-heartbeat-pane-racing"
    )

    let heartbeat = Task { @MainActor in
      try await fixture.responseAsync(from: endpoint, request: request)
    }

    await gate.waitForEntry()
    let workspace = try XCTUnwrap(
      fixture.workspaceStore.workspaces.first(where: { $0.id == "base" }))
    _ = workspace.tabStore.replacePaneContent(
      "pane-one-a-1",
      with: PaneContentRecord(
        id: "pane-one-a-1",
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(
          launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")
        ),
        fallbackTitle: "ssh prod"
      ),
      in: "tab-one-a"
    )
    let providerGeneration = fixture.providerGeneration()
    let contextGeneration = fixture.identity.contextGeneration
    let provider = fixture.nvimProvider(
      for: "pane-one-a-1",
      surfaceIdentity: Self.nvimSurface("%3")
    )

    await gate.resolve(nil)
    let response = try await heartbeat.value

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.diagnosticCode, "nvim_terminal_unavailable")
    XCTAssertEqual(fixture.providerGeneration(), providerGeneration)
    XCTAssertEqual(fixture.identity.contextGeneration, contextGeneration)
    XCTAssertEqual(
      fixture.nvimProvider(
        for: "pane-one-a-1",
        surfaceIdentity: Self.nvimSurface("%3")
      ),
      provider
    )
  }

}

actor NvimTmuxPaneProbeRunner: TmuxCommandRunning {
  private var output: String
  private var recordedRequests: [TmuxCommandRequest] = []

  init(output: String) {
    self.output = output
  }

  func run(_ request: TmuxCommandRequest) async -> TmuxCommandResult {
    recordedRequests.append(request)
    return .success(output)
  }

  func setOutput(_ output: String) {
    self.output = output
  }

  func requests() -> [TmuxCommandRequest] {
    recordedRequests
  }
}

actor NvimTmuxPaneProbeGate {
  private var didEnter = false
  private var entryWaiters: [CheckedContinuation<Void, Never>] = []
  private var resultWaiter:
    CheckedContinuation<LocalControlNvimTmuxIdentityValidationFailure?, Never>?

  func probe(
    _: NvimTmuxTerminalSurfaceIdentity
  ) async -> LocalControlNvimTmuxIdentityValidationFailure? {
    didEnter = true
    let waiters = entryWaiters
    entryWaiters = []
    for waiter in waiters {
      waiter.resume()
    }
    return await withCheckedContinuation { continuation in
      resultWaiter = continuation
    }
  }

  func waitForEntry() async {
    guard !didEnter else {
      return
    }
    await withCheckedContinuation { continuation in
      entryWaiters.append(continuation)
    }
  }

  func resolve(_ result: LocalControlNvimTmuxIdentityValidationFailure?) {
    resultWaiter?.resume(returning: result)
    resultWaiter = nil
  }
}

extension Array {
  fileprivate var only: Element? {
    count == 1 ? first : nil
  }
}
