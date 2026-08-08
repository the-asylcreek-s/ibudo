import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  func testDirectionalFocusActionsAreRejectedBeforeDispatch() throws {
    let fixture = LocalControlEndpointFixture()
    var didDispatch = false
    let endpoint = fixture.endpoint(
      runAction: { request, _, _ in
        didDispatch = true
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    for actionID in [
      "pane.focus_left",
      "pane.focus_right",
      "pane.focus_up",
      "pane.focus_down",
    ] {
      let response = try fixture.response(
        from: endpoint,
        request: Self.request(
          address: fixture.validPaneAddress(),
          intent: ["kind": "action.run", "action_id": actionID],
          requestID: "directional-focus-not-exposed"
        )
      )

      XCTAssertFalse(response.ok)
      XCTAssertEqual(response.error?.code, .actionUnavailable)
      XCTAssertEqual(response.error?.diagnosticCode, "action_not_allowlisted")
      XCTAssertFalse(didDispatch)
    }
  }

  func testPaneTargetActionDefaultsOmittedPaneToFocusedPane() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "default-focused-pane",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    ).get()

    XCTAssertEqual(result.target.paneID, "pane-one-a-1")
    XCTAssertEqual(result.request.payload["workspace_tab_id"], .string("tab-one-a"))
    XCTAssertEqual(result.request.payload["pane_id"], .string("pane-one-a-1"))
  }

  func testNonAllowlistedEdgeDelegationRejectsBeforeDispatch() {
    let fixture = LocalControlEndpointFixture()
    fixture.identity.recordFocusObservation(
      paneID: "pane-one-b-1",
      workspaceTabID: "tab-one-b",
      workspaceID: "base",
      at: fixture.now.addingTimeInterval(-1)
    )
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-10",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        originPane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(
        id: "pane.split_with_pane",
        payload: [
          "target_slot_id": .string("slot-delegate"),
          "edge": .string("right"),
        ]
      )
    )

    XCTAssertEqual(result.failure?.code, .actionUnavailable)
    XCTAssertEqual(result.failure?.diagnosticCode, "action_not_allowlisted")

    let response = bridge.dispatch(
      requestID: "request-10",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        originPane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(
        id: "pane.split_with_pane",
        payload: [
          "target_slot_id": .string("slot-delegate"),
          "edge": .string("right"),
        ]
      )
    )

    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, .actionUnavailable)
    XCTAssertEqual(response.error?.diagnosticCode, "action_not_allowlisted")
  }

  func testPaneRenameStillRequiresTitlePayload() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-11",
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
      request: ActionRequest(id: "pane.rename")
    )

    XCTAssertEqual(result.failure?.code, .invalidPayload)
    XCTAssertEqual(result.failure?.diagnosticCode, "invalid_payload")
  }

  func testWorkspaceTabGotoStillRequiresIndexPayload() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-12",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "workspace_tab.goto")
    )

    XCTAssertEqual(result.failure?.code, .invalidPayload)
    XCTAssertEqual(result.failure?.diagnosticCode, "invalid_payload")
  }

  func testWorkspaceTabSelectRequiresTabFreshnessButNotOriginPane() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "request-12b",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: nil,
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-b",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .availability,
      request: ActionRequest(id: "workspace_tab.select")
    ).get()

    XCTAssertEqual(result.request.payload["workspace_tab_id"], .string("tab-one-b"))
    XCTAssertNil(result.request.payload["pane_id"])
  }

  func testSlotHandleIsRejectedAsActionTarget() {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = bridge.normalizedAction(
      requestID: "request-13",
      address: fixture.address(
        window: "window:main",
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-a",
        pane: "slot:slot-one-a-1",
        originWorkspace: "workspace:base",
        originWorkspaceTab: "tab:tab-one-a",
        originPane: "pane:pane-one-a-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(id: "pane.focus")
    )

    XCTAssertEqual(result.failure?.code, .invalidSelector)
    XCTAssertEqual(result.failure?.diagnosticCode, "slot_not_action_target")
  }
}
