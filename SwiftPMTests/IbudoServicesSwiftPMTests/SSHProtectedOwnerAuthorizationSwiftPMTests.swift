import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

@Suite("SSH protected owner authorization")
struct SSHProtectedOwnerAuthorizationSwiftPMTests {
  @Test @MainActor
  func rejectedOwnerNeverRetrievesCredential() async {
    let coordinator = SSHSecretInsertionCoordinator(
      retrieve: { _ in
        Issue.record("Rejected peer reached Keychain retrieval")
        return .success(Data("secret".utf8))
      }, scheduler: .immediate)
    let target = SSHSecretInsertionTarget(
      paneContentID: "pane", profileID: UUID(), processGeneration: SSHProcessGeneration(),
      purpose: .loginPassword, credentialID: SSHCredentialID(UUID()))
    let result = await coordinator.insertResult(
      target: target, authorizeBeforeRetrieval: { false },
      deliver: { _, _ in
        Issue.record("Rejected peer reached delivery")
        return .delivered
      })
    #expect(result.outcome == .unavailable)
  }
}
