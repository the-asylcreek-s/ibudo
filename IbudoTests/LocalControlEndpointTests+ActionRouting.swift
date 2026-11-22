import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import XCTest

extension LocalControlEndpointTests {
  func testDirectionalFocusActionsDispatchOnlyForFreshPaneTargets() throws {
    let fixture = LocalControlEndpointFixture()
    var dispatched: [ActionID] = []
    let endpoint = fixture.endpoint(
      runAction: { request, _, _ in
        dispatched.append(request.id)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      }
    )

    for actionID in [
      "pane.focus_left",
      "pane.focus_right",
      "pane.focus_up",
      "pane.focus_down",
    ] {
      let intent = ["kind": "action.run", "action_id": actionID]
      var staleAddress = fixture.validPaneAddress()
      staleAddress["context_generation"] = fixture.identity.contextGeneration - 1
      let callCount = dispatched.count
      let stale = try fixture.response(
        from: endpoint,
        request: Self.request(address: staleAddress, intent: intent)
      )
      XCTAssertEqual(stale.error?.code, .staleRequest)
      XCTAssertEqual(stale.error?.diagnosticCode, "context_generation_mismatch")
      XCTAssertEqual(dispatched.count, callCount)

      let response = try fixture.response(
        from: endpoint,
        request: Self.request(address: fixture.validPaneAddress(), intent: intent)
      )
      XCTAssertTrue(response.ok)
      XCTAssertEqual(response.target?["pane"], "pane:pane-one-a-1")
      XCTAssertEqual(dispatched.last, ActionID(actionID))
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

  func testSplitWithPaneNormalizesSourceAndPreservesDestinationSlot() throws {
    let fixture = LocalControlEndpointFixture()
    let bridge = fixture.bridge()

    let result = try bridge.normalizedAction(
      requestID: "split-with-pane",
      address: fixture.address(
        workspace: "workspace:base",
        workspaceTab: "tab:tab-one-b",
        pane: "pane:pane-one-b-1",
        appBootID: fixture.identity.appBootID,
        contextGeneration: fixture.identity.contextGeneration
      ),
      kind: .run,
      request: ActionRequest(
        id: "pane.split_with_pane",
        payload: ["target_slot_id": .string("slot-delegate"), "edge": .string("right")]
      )
    ).get()

    XCTAssertEqual(result.request.payload["workspace_tab_id"], .string("tab-one-b"))
    XCTAssertEqual(result.request.payload["pane_id"], .string("pane-one-b-1"))
    XCTAssertEqual(result.request.payload["target_slot_id"], .string("slot-delegate"))
    XCTAssertEqual(result.request.payload["edge"], .string("right"))
  }

  func testTerminalCreationRejectsExplicitPaneAddress() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: try ActionRegistry.builtIns())
    )

    for kind in ["action.run", "action.availability"] {
      let response = try fixture.response(
        from: endpoint,
        request: Self.request(
          address: fixture.validPaneAddress(),
          intent: ["kind": kind, "action_id": "terminal.new_pane"]
        )
      )
      XCTAssertEqual(response.error?.code, .invalidSelector)
      XCTAssertEqual(response.error?.diagnosticCode, "pane_not_terminal_creation_target")
      XCTAssertNil(response.target)
    }
  }

  func testSlotArrangementRejectsMalformedWireIndexes() throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: try ActionRegistry.builtIns())
    )

    for actionID in ["pane.move_to_slot", "pane.reorder_in_slot"] {
      for index in [1e300, 1.5] {
        var payload: [String: Any] = ["target_index": index]
        if actionID == "pane.move_to_slot" {
          payload["target_slot_id"] = "slot-2"
        }
        for kind in ["action.run", "action.availability"] {
          let response = try fixture.response(
            from: endpoint,
            request: Self.request(
              address: fixture.validPaneAddress(),
              intent: [
                "kind": kind, "action_id": actionID,
                "payload": payload,
              ]
            )
          )
          XCTAssertEqual(response.error?.code, .invalidPayload)
        }
      }
    }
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
