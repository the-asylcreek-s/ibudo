import Foundation
import IbudoCore
import IbudoAppShell
import IbudoServices

extension SSHProfileEditorCredentialSaveRequest {
  func coordinationRequest() throws -> SSHCredentialProfileSaveRequest {
    let operation: SSHCredentialProfileOperation
    switch self.operation {
    case .create(let draft):
      operation = .create(draft)
    case .update(let profileID, let expectedRevision, let draft):
      operation = .update(
        profileID: profileID,
        expectedRevision: expectedRevision,
        draft: draft)
    }
    return try SSHCredentialProfileSaveRequest(
      operation: operation,
      credentials: credentials,
      administratorUsesLogin: administratorUsesLogin)
  }
}

func failedSSHCredentialResult() -> SSHCredentialCoordinationResult {
  try! SSHCredentialCoordinationResult(
    outcome: .failed,
    profileLinksCommitted: false,
    touchedPurposes: [],
    purposeOutcomes: [])
}
