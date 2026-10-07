import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  func testNvimOpenFileInIbudoHelperEnvelopeDispatchesForTrustedMatchingInstance() throws {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(
      Self.freshNvimProvider(cwd: "/workspace/project"),
      for: "pane-one-a-1"
    )
    let providerBefore = fixture.nvimProvider(for: "pane-one-a-1")
    var dispatchedRequests: [ActionRequest] = []
    var dispatchedPaneIDs: [PaneContentID?] = []
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: Self.nvimPreviewActionRegistry()),
      runAction: { request, context, confirmation in
        XCTAssertEqual(confirmation, .none)
        dispatchedRequests.append(request)
        dispatchedPaneIDs.append(context.deliveryTargetPane?.id)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-preview-accepted"
      )
    )

    XCTAssertTrue(response.ok)
    XCTAssertEqual(
      response.body?["receipt"]?.objectValue?["action_id"], .string("tool.nvim.open_file_in_ibudo"))
    XCTAssertEqual(response.target?["workspace"], "workspace:base")
    XCTAssertEqual(response.target?["workspace_tab"], "tab:tab-one-a")
    XCTAssertEqual(response.target?["pane"], "pane:pane-one-a-1")
    XCTAssertEqual(dispatchedRequests.map(\.id), ["tool.nvim.open_file_in_ibudo"])
    XCTAssertEqual(
      dispatchedRequests.first?.payload["path"], .string("/workspace/project/Sources/App.swift"))
    XCTAssertEqual(dispatchedPaneIDs, ["pane-one-a-1"])
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1"), providerBefore)
  }

  func testNvimOpenFileInIbudoHelperEnvelopeRejectsStaleContextGenerationWithoutDispatch()
    throws
  {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(
      Self.freshNvimProvider(cwd: "/workspace/project"),
      for: "pane-one-a-1"
    )
    let providerBefore = fixture.nvimProvider(for: "pane-one-a-1")
    var didDispatch = false
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: Self.nvimPreviewActionRegistry()),
      runAction: { _, _, _ in
        didDispatch = true
        return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo"))
      }
    )
    var staleAddress = fixture.validPaneAddress()
    staleAddress["context_generation"] = fixture.identity.contextGeneration - 1

    let response = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        address: staleAddress,
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-preview-stale-generation"
      )
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .staleRequest)
    XCTAssertEqual(response.error?.diagnosticCode, "context_generation_mismatch")
    XCTAssertFalse(didDispatch)
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1"), providerBefore)
  }

  func testNvimOpenFileInIbudoHelperEnvelopeRejectsMissingAndMismatchedSourceInstance()
    throws
  {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(
      Self.freshNvimProvider(cwd: "/workspace/project"),
      for: "pane-one-a-1"
    )
    let providerBefore = fixture.nvimProvider(for: "pane-one-a-1")
    var didDispatch = false
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: Self.nvimPreviewActionRegistry()),
      runAction: { _, _, _ in
        didDispatch = true
        return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file_in_ibudo"))
      }
    )

    let missingInstance = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim"],
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-preview-missing-instance"
      )
    )
    let mismatchedInstance = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "other-nvim"],
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-preview-wrong-instance"
      )
    )

    XCTAssertFalse(missingInstance.ok)
    XCTAssertEqual(missingInstance.error?.code, .unauthorizedSource)
    XCTAssertEqual(missingInstance.error?.diagnosticCode, "nvim_instance_missing")
    XCTAssertFalse(mismatchedInstance.ok)
    XCTAssertEqual(mismatchedInstance.error?.code, .staleRequest)
    XCTAssertEqual(mismatchedInstance.error?.diagnosticCode, "nvim_instance_mismatch")
    XCTAssertFalse(didDispatch)
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1"), providerBefore)
  }

  func testNvimOpenFileHelperEnvelopeRejectsMissingAndMismatchedSourceInstance()
    throws
  {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(
      Self.freshNvimProvider(cwd: "/workspace/project"),
      for: "pane-one-a-1"
    )
    let providerBefore = fixture.nvimProvider(for: "pane-one-a-1")
    var didDispatch = false
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: Self.nvimPreviewActionRegistry()),
      runAction: { _, _, _ in
        didDispatch = true
        return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file"))
      }
    )

    let missingInstance = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim"],
        actionID: "tool.nvim.open_file",
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-file-missing-instance"
      )
    )
    let mismatchedInstance = try fixture.response(
      from: endpoint,
      request: Self.nvimActionRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "other-nvim"],
        actionID: "tool.nvim.open_file",
        path: "/workspace/project/Sources/App.swift",
        requestID: "nvim-open-file-wrong-instance"
      )
    )

    XCTAssertFalse(missingInstance.ok)
    XCTAssertEqual(missingInstance.error?.code, .unauthorizedSource)
    XCTAssertEqual(missingInstance.error?.diagnosticCode, "nvim_instance_missing")
    XCTAssertFalse(mismatchedInstance.ok)
    XCTAssertEqual(mismatchedInstance.error?.code, .staleRequest)
    XCTAssertEqual(mismatchedInstance.error?.diagnosticCode, "nvim_instance_mismatch")
    XCTAssertFalse(didDispatch)
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1"), providerBefore)
  }

  func testContextCurrentReportsAddressedSSHRemoteContextWithoutLocalCWD() throws {
    let fixture = LocalControlEndpointFixture()
    fixture.replacePane(
      id: "pane-two-b-1",
      in: "tab-two-b",
      with: PaneContentRecord(
        id: "pane-two-b-1",
        displayIndex: 1,
        kind: .sshTerminal,
        sshTerminalContext: SSHTerminalPaneContext(
          launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
          reportedRemoteCWD: RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
        ),
        fallbackTitle: "ssh prod"
      )
    )
    let endpoint = fixture.endpoint()
    let address = fixture.validPaneAddress(
      workspace: "workspace:workspace-two",
      workspaceTab: "tab:tab-two-b",
      pane: "pane:pane-two-b-1"
    )

    let response = try fixture.response(
      from: endpoint,
      request: Self.request(address: address, intent: ["kind": "context.current"])
    )

    XCTAssertTrue(response.ok)
    let resolved = try XCTUnwrap(response.body?["resolved_terminal_context"]?.objectValue)
    XCTAssertEqual(resolved["pane_kind"], .string("sshTerminal"))
    XCTAssertEqual(resolved["cwd_source"], .string("ssh_remote"))
    XCTAssertEqual(resolved["has_local_cwd"], .bool(false))
    XCTAssertEqual(resolved["has_remote_cwd"], .bool(true))
    XCTAssertEqual(resolved["provider_statuses"]?.arrayValue?.count, 5)
  }

  func testProviderMutationMakesFreshnessAddressStale() throws {
    let fixture = LocalControlEndpointFixture()
    let address = fixture.address(
      workspace: "workspace:base",
      workspaceTab: "tab:tab-one-a",
      pane: "pane:pane-one-a-1",
      originWorkspace: "workspace:base",
      originWorkspaceTab: "tab:tab-one-a",
      originPane: "pane:pane-one-a-1",
      appBootID: fixture.identity.appBootID,
      contextGeneration: fixture.identity.contextGeneration
    )
    fixture.recordNvimProvider(
      NvimTerminalContextProviderSnapshot(status: .available, workingDirectory: "/provider-cwd"),
      for: "pane-one-a-1"
    )

    let result = fixture.bridge().normalizedAction(
      requestID: "stale-provider-context",
      address: address,
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "context_generation_mismatch")
  }

  func testTracesRecordBoundedFieldsAndOmitPayloadContent() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    let response = try fixture.response(
      from: endpoint,
      request: Self.request(
        address: fixture.validPaneAddress(),
        intent: [
          "kind": "action.run",
          "action_id": "pane.rename",
          "payload": ["title": "secret terminal buffer content"],
        ],
        requestID: "trace-request"
      )
    )

    XCTAssertTrue(response.ok)
    let line = try XCTUnwrap(fixture.traceLines.lines.last)
    XCTAssertTrue(line.contains("\"request.id\":\"trace-request\""))
    XCTAssertTrue(line.contains("\"source.tool\":\"tests\""))
    XCTAssertTrue(line.contains("\"intent.kind\":\"action.run\""))
    XCTAssertTrue(line.contains("\"action.id\":\"pane.rename\""))
    XCTAssertTrue(line.contains("\"target.pane\":\"pane:pane-one-a-1\""))
    XCTAssertFalse(line.contains("secret terminal buffer content"))
  }

}

extension LocalControlEndpointTests {
  func testNvimCommentIgnoresGlobalRevisionAndKeepsCapturedDestination() throws {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(Self.freshNvimProvider(cwd: "/workspace/project"), for: "pane-one-a-1")
    let capturedAddress = fixture.validPaneAddress()
    var dispatched: [ActionRequest] = []
    var endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: Self.nvimPreviewActionRegistry()),
      runAction: { request, context, _ in
        dispatched.append(request)
        XCTAssertEqual(context.deliveryTargetPane?.id, "pane-one-a-1")
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      })
    var failureCount = 0
    endpoint.nvimLifecycle.commentFailure = { _, _ in failureCount += 1 }
    _ = fixture.workspaceStore.selectedWorkspace?.tabStore.selectTab("tab-one-b")
    var changed = Self.freshNvimProvider(cwd: "/workspace/project")
    changed.currentFilePath = "/workspace/project/other.swift"
    fixture.recordNvimProvider(changed, for: "pane-one-a-1")
    for address in [capturedAddress, capturedAddress.filter { $0.key != "context_generation" }] {
      fixture.identity.advanceContextGeneration()
      let response = try fixture.response(from: endpoint, request: Self.nvimActionRequest(
        fixture: fixture, address: address, actionID: "tool.nvim.add_comment",
        path: "/workspace/project/captured.swift", requestID: "captured-comment"))
      XCTAssertTrue(response.ok, "\(String(describing: response.error))")
      XCTAssertEqual(response.target?["workspace_tab"], "tab:tab-one-a")
    }
    XCTAssertEqual(dispatched.count, 2)
    XCTAssertEqual(failureCount, 0)
    XCTAssertEqual(dispatched.first, dispatched.last)
    XCTAssertEqual(fixture.workspaceStore.selectedWorkspace?.tabStore.selectedTabID, "tab-one-b")
  }

  func testNvimCommentStillRejectsInvalidBootDestinationAndOwner() throws {
    let fixture = LocalControlEndpointFixture()
    fixture.recordNvimProvider(Self.freshNvimProvider(cwd: "/workspace/project"), for: "pane-one-a-1")
    var dispatched = false
    var endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: Self.nvimPreviewActionRegistry()),
      runAction: { request, _, _ in
        dispatched = true
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      })
    var failures: [LocalControlResponse] = []
    let activityStore = ActivityEventStore(database: try StorageTestFixture.migratedDatabase())
    endpoint.nvimLifecycle.commentFailure = { request, response in
      failures.append(response)
      NvimCommentActivityRecorder.recordLocalFailure(
        request: request, response: response, workspaceStore: fixture.workspaceStore,
        activityEventStore: activityStore)
    }
    let address = fixture.validPaneAddress().filter { $0.key != "context_generation" }
    for change in [
      ["app_boot_id": "old-boot"],
      ["workspace_tab": "tab:missing", "origin_workspace_tab": "tab:missing"],
      ["pane": "pane:missing", "origin_pane": "pane:missing"],
    ] {
      let response = try fixture.response(from: endpoint, request: Self.nvimActionRequest(
        fixture: fixture, address: address.merging(change) { _, new in new },
        actionID: "tool.nvim.add_comment", path: "/workspace/project/captured.swift", requestID: "invalid"))
      XCTAssertFalse(response.ok)
    }
    var replacement = Self.freshNvimProvider(cwd: "/workspace/project")
    replacement.instanceID = "replacement"
    fixture.recordNvimProvider(replacement, for: "pane-one-a-1")
    let response = try fixture.response(from: endpoint, request: Self.nvimActionRequest(
      fixture: fixture, address: address, actionID: "tool.nvim.add_comment",
      path: "/workspace/project/captured.swift", requestID: "old-owner"))
    XCTAssertEqual(response.error?.diagnosticCode, "nvim_instance_mismatch")
    XCTAssertFalse(dispatched)
    XCTAssertEqual(failures.count, 4)
    let events = try activityStore.recent(limit: 10)
    XCTAssertEqual(events.count, 4)
    XCTAssertEqual(events.first?.draft.context.paneID, "pane-one-a-1")
    XCTAssertEqual(events.first?.draft.context.workspaceTabID, "tab-one-a")
    XCTAssertFalse(String(describing: events).contains("captured.swift"))
    let traces = fixture.traceLines.lines.joined(separator: "\n")
    XCTAssertTrue(traces.contains("tool.nvim.add_comment"))
    XCTAssertFalse(traces.contains("captured.swift"))
  }

  private static func nvimActionRequest(
    fixture: LocalControlEndpointFixture,
    source: [String: Any] = ["kind": "helper", "tool": "nvim", "instance_id": "nvim-1"],
    address: [String: Any]? = nil,
    actionID: String = "tool.nvim.open_file_in_ibudo",
    path: String,
    sourceLabel: String? = nil,
    requestID: String
  ) -> [String: Any] {
    var payload: [String: Any] = ["path": path]
    if let sourceLabel {
      payload["source_label"] = sourceLabel
    }
    return request(
      source: source,
      address: address ?? fixture.validPaneAddress(),
      intent: [
        "kind": "action.run",
        "action_id": actionID,
        "payload": payload,
      ],
      requestID: requestID
    )
  }

  private static func nvimPreviewActionRegistry() -> ActionRegistry {
    try! ActionRegistry(descriptors: [
      LocalControlEndpointFixture.descriptor(
        id: "tool.nvim.add_comment", fields: ["path": ActionPayloadField(.string)]),
      LocalControlEndpointFixture.descriptor(
        id: "tool.nvim.open_file",
        fields: [
          "path": ActionPayloadField(.string),
          "mode": ActionPayloadField(.string, required: false),
          "pane_id": ActionPayloadField(.string, required: false),
        ]),
      LocalControlEndpointFixture.descriptor(
        id: "tool.nvim.open_file_in_ibudo",
        fields: [
          "path": ActionPayloadField(.string),
          "source_label": ActionPayloadField(.string, required: false),
        ]),
    ])
  }

  private static func freshNvimProvider(cwd: String) -> NvimTerminalContextProviderSnapshot {
    NvimTerminalContextProviderSnapshot(
      status: .available,
      workingDirectory: cwd,
      instanceID: "nvim-1",
      lastSeenAt: Date(timeIntervalSinceReferenceDate: 1_000),
      staleAfter: Date(timeIntervalSinceReferenceDate: 1_030).timeIntervalSince1970
    )
  }

}
