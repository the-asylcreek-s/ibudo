import Foundation
import IbudoCommands
import IbudoCore
import XCTest

@MainActor
final class LocalControlSSHProfileDispatchTests: XCTestCase {
  func testAsyncProfileConnectionKeepsExplicitWorkspaceAndTabWithoutPaneAddress() async throws {
    let fixture = LocalControlEndpointFixture()
    let profile = try SSHProfile(
      id: UUID(),
      profileRevision: 7,
      displayName: "Production",
      address: "saved.example.com",
      username: "deploy",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    var receivedIdentity: SSHPaneLaunchIdentity?
    var receivedContext: ActionContextSnapshot?
    let handlers = SSHActionHandlers(
      resolveProfileIdentity: { id in id == profile.id ? identity : nil },
      createPaneIdentity: { identity, context in
        receivedIdentity = identity
        receivedContext = context
        return .succeeded
      }
    )
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: try ActionRegistry.builtIns(sshActions: handlers))
    )
    var address = fixture.validTabAddress()
    address["workspace"] = "workspace:workspace-two"
    address["workspace_tab"] = "tab:tab-two-b"
    let response = try await fixture.responseAsync(
      from: endpoint,
      request: LocalControlEndpointTests.request(
        address: address,
        intent: [
          "kind": "action.run",
          "action_id": "ssh.connect_profile",
          "payload": ["profile_id": profile.id.uuidString],
        ]
      )
    )

    XCTAssertTrue(response.ok, "\(String(describing: response.error))")
    XCTAssertEqual(receivedIdentity, identity)
    XCTAssertEqual(receivedContext?.workspace?.id, "workspace-two")
    XCTAssertEqual(receivedContext?.workspaceTab?.id, "tab-two-b")
    XCTAssertEqual(response.target?["workspace"], "workspace:workspace-two")
    XCTAssertEqual(response.target?["workspace_tab"], "tab:tab-two-b")
    XCTAssertEqual(fixture.workspaceStore.selectedWorkspaceID, "base")
  }

  func testRetiredActionsAndStaleProfileRequestsCannotCreatePanes() async throws {
    let fixture = LocalControlEndpointFixture()
    var didCreate = false
    let handlers = SSHActionHandlers(createPaneIdentity: { _, _ in
      didCreate = true
      return .succeeded
    })
    let endpoint = fixture.endpoint(
      dispatcher: ActionDispatcher(registry: try ActionRegistry.builtIns(sshActions: handlers))
    )
    for actionID in ["ssh.new_pane", "ssh.open_new_pane_modal"] {
      let response = try await fixture.responseAsync(
        from: endpoint,
        request: LocalControlEndpointTests.request(
          address: fixture.validTabAddress(),
          intent: ["kind": "action.run", "action_id": actionID]
        )
      )
      XCTAssertFalse(response.ok)
    }
    var staleAddress = fixture.validTabAddress()
    staleAddress["app_boot_id"] = "old-boot"
    let response = try await fixture.responseAsync(
      from: endpoint,
      request: LocalControlEndpointTests.request(
        address: staleAddress,
        intent: [
          "kind": "action.run",
          "action_id": "ssh.connect_profile",
          "payload": ["profile_id": UUID().uuidString],
        ]
      )
    )
    XCTAssertEqual(response.error?.diagnosticCode, "app_boot_id_mismatch")
    XCTAssertFalse(didCreate)
  }
}
