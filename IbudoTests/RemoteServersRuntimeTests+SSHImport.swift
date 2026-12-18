import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

extension RemoteServersRuntimeTests {
  private static let importMethods = ForwardedWorkspacePanels.profileListMethods.union([
    "ssh.import.preview", "ssh.import.commit",
  ])

  func testRemoteSSHImportPreviewsAndCommitsOnlyOnTheOwner() async throws {
    let localTransport = LocalRequestSpy()
    let transport = SessionPersistenceTransport(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try twoWorkspaceRows()))
    ])
    let (local, remote, _) = try await localControlFixture(
      localTransport: localTransport, remoteTransport: transport, methods: Self.importMethods)
    await remote.panels.profiles.waitForPendingLoadForTesting()
    var context = remote.actionContext()
    context.focusedWindowID = "main-window"

    XCTAssertFalse(remote.panels.unavailableActions.contains("ssh.import_openssh_config"))
    assertSuccess(
      local.actionDispatcher.dispatch(ActionRequest(id: "ssh.import_openssh_config"), context: context))
    await remote.panels.importCoordinator.waitForImportForTesting()

    let state = remote.panels.importState
    XCTAssertEqual(state.preview?.aliases.map(\.alias), ["web1", "old"])
    XCTAssertEqual(state.selectedAliasList, ["web1"])
    await state.confirm(using: remote.panels.importCoordinator.confirm)

    XCTAssertEqual(state.confirmationResult, .succeeded(importedCount: 1))
    let owner = await transport.sshOperationMethods
    let commits = await transport.importCommits
    let localRequests = await localTransport.requests
    XCTAssertEqual(owner, ["ssh.import.preview", "ssh.import.commit"])
    XCTAssertEqual(commits, [["web1"]])
    XCTAssertEqual(localRequests, 0)
  }

  func testRemoteInvalidProfileRecoveryAndDeletionReachTheOwner() async throws {
    let transport = SessionPersistenceTransport(replies: [
      .layout("remote", ServerSessionSnapshot(rows: try twoWorkspaceRows()))
    ])
    let invalidID = UUID()
    await transport.setPanelInvalidProfile(invalidID)
    let (local, remote, _) = try await localControlFixture(
      remoteTransport: transport,
      methods: ForwardedWorkspacePanels.profileListMethods.union([
        "ssh.profiles.read", "ssh.profiles.update", "ssh.profiles.delete",
        "ssh.profiles.recovery", "ssh.profiles.recover",
        "ssh.profiles.invalidDeletionToken", "ssh.profiles.deleteInvalid",
      ]))
    await remote.panels.profiles.waitForPendingLoadForTesting()
    let context = remote.actionContext()

    let edit = try await local.actionDispatcher.dispatchAsync(
      SSHProfilesPanelActionRequests.edit(invalidID), context: context)
    assertSuccess(edit)
    let review = try XCTUnwrap(remote.panels.profileState.invalidProfileReview)

    let request = SSHProfilesPanelActionRequests.deleteInvalid(
      profileID: invalidID, token: review.deletionToken)
    guard
      case .requiresConfirmation(let prompt) = try await local.actionDispatcher.dispatchAsync(
        request, context: context)
    else { return XCTFail("Expected the deletion to ask for confirmation") }
    assertSuccess(
      try await local.actionDispatcher.dispatchAsync(
        request, context: context, confirmation: .confirmed(prompt.id)))

    let owner = await transport.sshOperationMethods
    XCTAssertEqual(owner.first, "ssh.profiles.recovery")
    XCTAssertTrue(owner.contains("ssh.profiles.invalidDeletionToken"))
    XCTAssertEqual(owner.last, "ssh.profiles.deleteInvalid")
  }
}
