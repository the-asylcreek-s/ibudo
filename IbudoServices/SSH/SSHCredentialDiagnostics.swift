import Foundation
import IbudoCore

public enum SSHCredentialDiagnosticOperation: String, Sendable, Equatable {
  case save
  case deletePurpose = "delete_purpose"
  case deleteProfile = "delete_profile"
  case repairPendingDeletions = "repair_pending_deletions"
}

public struct SSHCredentialDiagnostics: Sendable {
  public typealias Sink = @Sendable ([String: String]) -> Void

  private let sink: Sink

  public init(sink: @escaping Sink = { _ in }) {
    self.sink = sink
  }

  public func record(
    operation: SSHCredentialDiagnosticOperation,
    result: SSHCredentialCoordinationResult,
    startedAt: Date,
    finishedAt: Date,
    cleanupCount: Int
  ) {
    let duration = max(0, min(86_400_000, Int(finishedAt.timeIntervalSince(startedAt) * 1_000)))
    sink([
      "operation": operation.rawValue,
      "outcome": result.outcome.rawValue,
      "duration_ms": String(duration),
      "purpose_count": String(min(result.touchedPurposes.count, SSHCredentialPurpose.allCases.count)),
      "cleanup_count": String(min(max(0, cleanupCount), SSHCredentialPurpose.allCases.count)),
    ])
  }
}
