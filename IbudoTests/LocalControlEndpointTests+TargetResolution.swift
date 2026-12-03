import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  func testCanonicalHandleResolutionBuildsAddressedContext() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "request-1",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:workspace-two",
        workspaceTab: "tab:tab-two-b",
        pane: "pane:pane-two-b-1",
        originWorkspace: "workspace:workspace-two",
        originWorkspaceTab: "tab:tab-two-b",
        originPane: "pane:pane-two-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    ).get()

    XCTAssertEqual(result.request.payload["workspace_tab_id"], .string("tab-two-b"))
    XCTAssertEqual(result.request.payload["pane_id"], .string("pane-two-b-1"))
    XCTAssertEqual(result.target.workspaceID, "workspace-two")
    XCTAssertEqual(result.target.workspaceTabID, "tab-two-b")
    XCTAssertEqual(result.target.paneID, "pane-two-b-1")
    XCTAssertEqual(result.context.workspace?.id, "workspace-two")
    XCTAssertEqual(result.context.workspaceTab?.id, "tab-two-b")
    XCTAssertNil(result.context.keyboardOwnerPane)
    XCTAssertEqual(result.context.deliveryTargetPane?.id, "pane-two-b-1")
    XCTAssertEqual(fixture.workspaceStore.selectedWorkspaceID, "base")
    XCTAssertEqual(fixture.workspaceStore.selectedTabStore.selectedTabID, "tab-one-a")
  }

  func testSelectorResolutionWithinResolvedOwners() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "request-2",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:#2",
        workspaceTab: "tab:#2",
        pane: "pane:#1",
        originWorkspace: "workspace:workspace-two",
        originWorkspaceTab: "tab:tab-two-b",
        originPane: "pane:pane-two-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    ).get()

    XCTAssertEqual(result.target.workspaceID, "workspace-two")
    XCTAssertEqual(result.target.workspaceTabID, "tab-two-b")
    XCTAssertEqual(result.target.paneID, "pane-two-b-1")
    XCTAssertEqual(result.target.canonicalTargetHandles["workspace"], "workspace:workspace-two")
    XCTAssertEqual(result.target.canonicalTargetHandles["workspace_tab"], "tab:tab-two-b")
    XCTAssertEqual(result.target.canonicalTargetHandles["pane"], "pane:pane-two-b-1")
  }

  func testMissingSelectorTargetReturnsPreDispatchFailure() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-3",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:#99",
        workspaceTab: nil,
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .targetNotFound)
    XCTAssertEqual(result.failure?.diagnosticCode, "workspace_not_found")
  }

  func testExplicitMissingHandlesReturnStaleTarget() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let missingWorkspace = bridge.normalizedAction(
      requestID: "missing-workspace-handle",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:missing",
        workspaceTab: nil,
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )
    XCTAssertEqual(missingWorkspace.failure?.code, .staleTarget)
    XCTAssertEqual(missingWorkspace.failure?.diagnosticCode, "workspace_stale")

    let missingTab = bridge.normalizedAction(
      requestID: "missing-tab-handle",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:missing",
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )
    XCTAssertEqual(missingTab.failure?.code, .staleTarget)
    XCTAssertEqual(missingTab.failure?.diagnosticCode, "workspace_tab_stale")

    let missingPane = bridge.normalizedAction(
      requestID: "missing-pane-handle",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:missing",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )
    XCTAssertEqual(missingPane.failure?.code, .staleTarget)
    XCTAssertEqual(missingPane.failure?.diagnosticCode, "pane_stale")
  }

  func testSelectorNoMatchRemainsTargetNotFound() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "missing-tab-selector",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:#99",
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .targetNotFound)
    XCTAssertEqual(result.failure?.diagnosticCode, "workspace_tab_not_found")
  }

  func testUnknownAndExcludedActionsRejectBeforeTargetAndFreshnessResolution() throws {
    let fixture = LocalControlEndpointFixture()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry(descriptors: [
        LocalControlEndpointFixture.descriptor(id: "git.open", fields: [:])
      ]))
    let bridge = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: fixture.workspaceStore,
        identity: fixture.identity
      ),
      dispatcher: dispatcher
    )
    let missingFreshnessAndTarget = fixture.address(
      window: "window:main",
      workspace: "workspace:missing",
      workspaceTab: "tab:missing",
      pane: "pane:missing"
    )

    let unknown = bridge.normalizedAction(
      requestID: "unknown-before-target",
      address: missingFreshnessAndTarget,
      kind: .run,
      request: ActionRequest(id: "unknown.action")
    )
    XCTAssertEqual(unknown.failure?.code, .unknownAction)
    XCTAssertEqual(unknown.failure?.diagnosticCode, "unknown_action")

    let excluded = bridge.normalizedAction(
      requestID: "excluded-before-target",
      address: missingFreshnessAndTarget,
      kind: .run,
      request: ActionRequest(id: "git.open")
    )
    XCTAssertEqual(excluded.failure?.code, .actionUnavailable)
    XCTAssertEqual(excluded.failure?.diagnosticCode, "action_not_allowlisted")
  }

  func testWorkspaceSelectionBindsPayloadToFreshAddress() throws {
    let fixture = LocalControlEndpointFixture()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns()
    )
    let bridge = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: fixture.workspaceStore, identity: fixture.identity
      ),
      dispatcher: dispatcher
    )
    let address = fixture.address(
      workspace: "workspace:#2",
      workspaceTab: "tab:#2",
      originWorkspace: "workspace:base",
      originWorkspaceTab: "tab:tab-one-a",
      appBootID: fixture.identity.appBootID,
      contextGeneration: fixture.identity.contextGeneration
    )
    let request = ActionRequest(id: "workspace.select")
    let result = try bridge.normalizedAction(
      requestID: nil, address: address, kind: .run, request: request
    ).get()

    XCTAssertEqual(result.request.payload["workspace_id"], .string("workspace-two"))
    XCTAssertEqual(result.target.workspaceTabID, "tab-two-b")
    XCTAssertNil(result.target.paneID)

    let conflicting = bridge.normalizedAction(
      requestID: nil, address: address, kind: .run,
      request: ActionRequest(id: "workspace.select", payload: ["workspace_id": .string("base")])
    )
    XCTAssertEqual(conflicting.failure?.diagnosticCode, "target_payload_mismatch")

    let staleAddress = fixture.address(
      workspace: "workspace:workspace-two",
      workspaceTab: "tab:tab-two-b",
      appBootID: fixture.identity.appBootID,
      contextGeneration: fixture.identity.contextGeneration - 1
    )
    for kind in [LocalControlActionIntentKind.run, .availability] {
      let stale = bridge.normalizedAction(
        requestID: nil, address: staleAddress, kind: kind, request: request
      )
      XCTAssertEqual(stale.failure?.diagnosticCode, "context_generation_mismatch")
    }
  }

  func testServerQualifiedWorkspaceActionsKeepTheirDestinationWorkspace() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: fixture.workspaceStore, identity: fixture.identity
      ),
      dispatcher: ActionDispatcher(registry: try ActionRegistry.builtIns())
    )
    let address = fixture.address(
      workspace: "workspace:base",
      workspaceTab: "tab:tab-one-a",
      appBootID: fixture.identity.appBootID,
      contextGeneration: fixture.identity.contextGeneration
    )
    let destination: [String: ActionPayload] = [
      "workspace_id": .string("remote-workspace"), "server": .string("mini"),
    ]
    for (id, extra) in [
      ("workspace.select", [:]), ("workspace.rename", ["name": ActionPayload.string("Renamed")]),
      ("workspace.delete", [:]),
    ] as [(ActionID, [String: ActionPayload])] {
      let result = try bridge.normalizedAction(
        requestID: nil, address: address, kind: .run,
        request: ActionRequest(id: id, payload: destination.merging(extra) { $1 })
      ).get()
      XCTAssertEqual(result.request.payload["workspace_id"], .string("remote-workspace"), "\(id)")
    }
  }

  func testStaleRequestFailsBeforeDispatch() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration - 1
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "context_generation_mismatch")
  }

  func testCanonicalFreshnessFieldsSatisfyOriginIdentity() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "canonical-freshness",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    ).get()

    XCTAssertEqual(result.target.workspaceID, "base")
    XCTAssertEqual(result.target.workspaceTabID, "tab-one-a")
    XCTAssertEqual(result.target.paneID, "pane-one-a-1")
  }

  func testFocusedHelperOriginCanTargetDifferentExplicitPane() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "cross-pane-target",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    ).get()

    XCTAssertEqual(result.target.workspaceTabID, "tab-one-b")
    XCTAssertEqual(result.target.paneID, "pane-one-b-1")
    XCTAssertEqual(result.request.payload["workspace_tab_id"], .string("tab-one-b"))
    XCTAssertEqual(result.request.payload["pane_id"], .string("pane-one-b-1"))
  }

  func testMissingFreshnessFieldsFailAsInvalidRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4b",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1"
      ),
      kind: .availability,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "missing_app_boot_id")
  }

  func testMissingOriginWorkspaceFreshnessFailsAsInvalidRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4c",
      address: fixture.address(
        window: "window:main",
        workspace: nil,
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "missing_origin_workspace")
  }

  func testTargetSelectorsDoNotSatisfyOriginFreshness() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4c-selector",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:active",
        workspaceTab: "tab:active",
        pane: "pane:focused",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "missing_origin_workspace")
  }

  func testMissingOriginTabFreshnessFailsAsInvalidRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4d",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: nil,
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .availability,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "missing_origin_workspace_tab")
  }

  func testMissingOriginPaneFreshnessFailsAsInvalidRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4e",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "missing_origin_pane")
  }

  func testDuplicateDisplayIndexSelectorReturnsAmbiguousTarget() {
    let fixture = LocalControlEndpointFixture(duplicateBaseTabDisplayIndex: true)
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "duplicate-tab-index",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:#1",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .ambiguousTarget)
    XCTAssertEqual(result.failure?.diagnosticCode, "workspace_tab_selector_ambiguous")
  }

  func testMismatchedOriginWorkspaceFreshnessFailsAsStaleRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4f",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:workspace-two",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "origin_workspace_tab_mismatch")
  }

  func testMismatchedOriginTabFreshnessFailsAsStaleRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4g",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .availability,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "origin_pane_mismatch")
  }

  func testMismatchedOriginPaneFreshnessFailsAsStaleRequest() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-4h",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .staleRequest)
    XCTAssertEqual(result.failure?.diagnosticCode, "origin_pane_mismatch")
  }

  func testPayloadTargetMismatchFailsBeforeDispatch() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-5",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(
        id: "pane.focus",
        payload: ["pane_id": .string("pane-two-a-1")]
      )
    )

    XCTAssertEqual(result.failure?.code, .invalidPayload)
    XCTAssertEqual(result.failure?.diagnosticCode, "target_payload_mismatch")
  }

  func testRegisteredNonAllowlistedActionRejectsBeforePayloadNormalization() {
    let fixture = LocalControlEndpointFixture()
    let dispatcher = ActionDispatcher(
      registry: try! ActionRegistry(descriptors: [
        LocalControlEndpointFixture.descriptor(
          id: "git.open",
          fields: ["path": ActionPayloadField(.string)]
        )
      ]))
    let bridge = LocalControlDispatchBridge(
      resolver: LocalControlTargetResolver(
        workspaceStore: fixture.workspaceStore,
        identity: fixture.identity
      ),
      dispatcher: dispatcher
    )

    let response = bridge.dispatch(
      requestID: "non-allowlisted-bad-payload",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "pane:pane-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "git.open")
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .actionUnavailable)
    XCTAssertEqual(response.error?.diagnosticCode, "action_not_allowlisted")
  }

}
