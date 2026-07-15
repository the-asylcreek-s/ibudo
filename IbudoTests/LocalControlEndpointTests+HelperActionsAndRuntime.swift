import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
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
          hostIntent: SSHHostIntent(rawHost: "prod"),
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

  func testRejectedHelperDirectionalFocusRequestsDoNotDispatchOrMutateState() throws {
    let actionIDs: [ActionID] = [
      "pane.focus_left",
      "pane.focus_right",
      "pane.focus_up",
      "pane.focus_down",
    ]
    let cases:
      [(
        requestID: String,
        source: [String: Any],
        unsupportedTools: Set<String>,
        address: (LocalControlEndpointFixture) -> [String: Any],
        payload: [String: Any]?,
        expectedCode: LocalControlErrorCode,
        expectedDiagnosticCode: String
      )] = [
        (
          "helper-focus-stale-boot",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["app_boot_id": "old-boot"]) { _, new in new }
          },
          nil,
          .staleRequest,
          "app_boot_id_mismatch"
        ),
        (
          "helper-focus-stale-generation",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging([
              "window": "window:main",
              "context_generation": 0,
            ]) { _, new in new }
          },
          nil,
          .staleRequest,
          "context_generation_mismatch"
        ),
        (
          "helper-focus-invalid-window",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["window": "window:stale"]) { _, new in new }
          },
          nil,
          .targetNotFound,
          "window_not_found"
        ),
        (
          "helper-focus-unsupported-tool",
          ["kind": "helper", "tool": "old-helper", "instance_id": "helper-1"],
          ["old-helper"],
          { fixture in fixture.validPaneAddress() },
          nil,
          .unsupportedSource,
          "unsupported_source_tool"
        ),
        (
          "helper-focus-origin-workspace-mismatch",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["origin_workspace": "workspace:workspace-two"]) {
              _, new in new
            }
          },
          nil,
          .staleRequest,
          "origin_workspace_tab_mismatch"
        ),
        (
          "helper-focus-origin-tab-mismatch",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["origin_workspace_tab": "tab:tab-one-b"]) {
              _, new in new
            }
          },
          nil,
          .staleRequest,
          "origin_pane_mismatch"
        ),
        (
          "helper-focus-origin-pane-mismatch",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["origin_pane": "pane:pane-one-b-1"]) { _, new in
              new
            }
          },
          nil,
          .staleRequest,
          "origin_pane_mismatch"
        ),
        (
          "helper-focus-missing-pane-selector",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["pane": "pane:#99"]) { _, new in new }
          },
          nil,
          .targetNotFound,
          "pane_not_found"
        ),
        (
          "helper-focus-stale-pane",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in
            fixture.validPaneAddress().merging(["pane": "pane:missing"]) { _, new in new }
          },
          nil,
          .staleTarget,
          "pane_stale"
        ),
        (
          "helper-focus-payload-pane-mismatch",
          ["kind": "helper", "tool": "tests", "instance_id": "helper-1"],
          [],
          { fixture in fixture.validPaneAddress() },
          ["pane_id": "pane-two-a-1"],
          .invalidPayload,
          "target_payload_mismatch"
        ),
      ]

    for actionID in actionIDs {
      for testCase in cases {
        let fixture = LocalControlEndpointFixture()
        fixture.recordNvimProvider(
          Self.freshNvimProvider(cwd: "/workspace/project"),
          for: "pane-one-a-1"
        )
        let providerBefore = fixture.nvimProvider(for: "pane-one-a-1")
        let selectedTabBefore = fixture.workspaceStore.selectedTabStore.selectedTabID
        let focusedPaneBefore =
          fixture.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID
        var dispatchCount = 0
        let endpoint = fixture.endpoint(
          runAction: { request, _, _ in
            dispatchCount += 1
            fixture.workspaceStore.selectedTabStore.selectTab("tab-one-b")
            return .succeeded(ActionDispatchReceipt(actionID: request.id))
          },
          sourcePolicy: LocalControlSourcePolicy(unsupportedTools: testCase.unsupportedTools)
        )
        let requestID = "\(testCase.requestID)-\(actionID.rawValue)"

        let response = try fixture.response(
          from: endpoint,
          request: Self.request(
            source: testCase.source,
            address: testCase.address(fixture),
            intent: [
              "kind": "action.run",
              "action_id": actionID.rawValue,
              "payload": testCase.payload ?? [:],
            ],
            requestID: requestID
          )
        )

        XCTAssertFalse(response.ok, requestID)
        XCTAssertEqual(response.error?.code, testCase.expectedCode, requestID)
        XCTAssertEqual(
          response.error?.diagnosticCode,
          testCase.expectedDiagnosticCode,
          requestID
        )
        XCTAssertEqual(dispatchCount, 0, requestID)
        XCTAssertEqual(fixture.workspaceStore.selectedTabStore.selectedTabID, selectedTabBefore)
        XCTAssertEqual(
          fixture.workspaceStore.selectedTabStore.selectedTab?.focusState.selectedPaneContentID,
          focusedPaneBefore
        )
        XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1"), providerBefore)
      }
    }
  }
}

extension LocalControlEndpointTests {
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
