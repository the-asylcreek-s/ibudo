import XCTest

@MainActor
final class SSHCredentialPrivacyAcceptanceTests: XCTestCase {
  func testCredentialSentinelsStayOutOfProductionFlowsAndForbiddenSurfaces() async throws {
    let evidence = try await SSHCredentialPrivacyAcceptanceHarness.capture()

    XCTAssertEqual(Set(SSHCredentialPrivacySentinels.values).count, 8)
    XCTAssertEqual(evidence.leakedSentinels, [])
    XCTAssertEqual(evidence.observedTransientSentinels, Set(SSHCredentialPrivacySentinels.values))
    XCTAssertEqual(evidence.coveredFlows, Self.requiredFlows)
    XCTAssertEqual(evidence.coveredSurfaceNames, Self.requiredSurfaceNames)
    XCTAssertEqual(evidence.dynamicSurfaceNames, Self.requiredDynamicSurfaceNames)
    XCTAssertEqual(evidence.structuralSurfaceNames, Self.requiredStructuralSurfaceNames)
    XCTAssertEqual(evidence.invalidSurfaceEvidence, [])
    XCTAssertTrue(evidence.pendingDeletionContainsOnlyBoundedState)
    XCTAssertTrue(evidence.disposableStorageRemoved)
    XCTAssertTrue(evidence.actionRequestsAreSecretFree)
    XCTAssertTrue(evidence.diagnosticValuesAreBounded)
    XCTAssertTrue(evidence.secretBearingRequestTypesAreIsolated)
    XCTAssertTrue(evidence.hostedAccessibilityContainsEnteredState)
  }

  private static let requiredFlows: Set<String> = [
    "add", "cancel", "duplication", "edit", "failure", "profile deletion failure",
    "purpose deletion", "replacement", "reuse and unshare",
  ]

  private static let requiredSurfaceNames: Set<String> = [
    "action requests", "argv", "backups", "caches", "Codable", "crash metadata",
    "diagnostics", "environment", "exports", "logs", "pasteboard", "restoration",
    "secret-bearing request types", "SQLite/WAL/SHM", "temporary files", "traces",
    "UI accessibility", "UI snapshots", "UserDefaults",
  ]

  private static let requiredDynamicSurfaceNames = requiredSurfaceNames.subtracting(
    requiredStructuralSurfaceNames)

  private static let requiredStructuralSurfaceNames: Set<String> = [
    "backups", "caches", "crash metadata", "exports", "secret-bearing request types",
  ]
}
