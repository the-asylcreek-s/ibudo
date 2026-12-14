import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell
@testable import IbudoDebug
@testable import IbudoStorage

@MainActor
final class SSHSecretInsertionPrivacyAcceptanceTests: XCTestCase {
  func testProductionDiagnosticSerializationContainsOnlyStrictAllowlist() throws {
    let traceURL = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ibudo-ssh-secret-insertion-diagnostic-\(UUID().uuidString).ndjson")
    defer { try? FileManager.default.removeItem(at: traceURL) }
    let writer = RuntimeTraceFileWriter(traceURL: traceURL)
    let sink = AppDiagnosticsBootstrap.sshSecretInsertionDiagnosticsSink(writer: writer)

    try sink([
      "operation_family": "ssh_secret_insertion",
      "outcome": "delivery_failed",
      "duration_bucket": "under_one_second",
      "delivery_may_be_partial": "true",
      "prohibited_extra": "must-not-serialize",
    ])
    writer.flushForTesting()

    let line = try XCTUnwrap(
      String(contentsOf: traceURL, encoding: .utf8)
        .split(separator: "\n").first.map(String.init))
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String])
    XCTAssertEqual(
      object,
      [
        "operation_family": "ssh_secret_insertion",
        "outcome": "delivery_failed",
        "duration_bucket": "under_one_second",
        "delivery_may_be_partial": "true",
      ])
    XCTAssertFalse(line.contains("traceId"))
    XCTAssertFalse(line.contains("spanId"))
    XCTAssertFalse(line.contains("startedAt"))
    XCTAssertFalse(line.contains("durationMs"))
    XCTAssertFalse(line.contains("status"))
    XCTAssertFalse(line.contains("events"))
    XCTAssertFalse(line.contains("prohibited_extra"))
  }

  func testAllOutcomesEmitOnlyDedicatedBoundedDiagnosticsAndAccessibilityCopy() async {
    let cases: [(Result<Data, SSHCredentialKeychainError>, SSHSecretInsertionDeliveryResult)] = [
      (.success(Self.secret), .delivered),
      (.success(Data()), .delivered),
      (.failure(.cancelled), .delivered),
      (.failure(.authenticationDenied), .delivered),
      (.failure(.itemMissing), .delivered),
      (.failure(.lockedOrUnavailable), .delivered),
      (.success(Self.secret), .unavailable),
      (.success(Self.secret), .failedBeforeDelivery),
      (.success(Self.secret), .failedMayBePartial),
    ]

    for (retrieval, delivery) in cases {
      let diagnostics = SSHSecretInsertionPrivacyDiagnosticCollector()
      let coordinator = SSHSecretInsertionCoordinator(
        retrieve: { _ in retrieval },
        scheduler: .immediate,
        diagnostics: diagnostics.record)
      let result = await coordinator.insertResult(target: Self.target) { _, _ in delivery }
      let feedback =
        SSHSecretInsertionFeedback.message(
          for: SSHSecretInsertionFeedback.actionResult(
            result,
            actionID: SSHSecretInsertionActionID.loginPassword)) ?? ""

      XCTAssertFalse(Self.containsSentinel(feedback))
      XCTAssertEqual(diagnostics.values.count, 1)
      XCTAssertFalse(Self.containsSentinel(String(describing: diagnostics.values)))
      XCTAssertEqual(
        Set(diagnostics.values[0].keys),
        result.outcome == .deliveryFailed
          ? ["operation_family", "outcome", "duration_bucket", "delivery_may_be_partial"]
          : ["operation_family", "outcome", "duration_bucket"])
    }
  }

  private static let secret = Data("secret-sentinel-ssh-secret-insertion-5c38".utf8)
  private static let fileForbiddenValues = [
    "secret-sentinel-ssh-secret-insertion-5c38",
    "raw-error-sentinel-ssh-secret-insertion",
    "/private/tmp/path-sentinel-ssh-secret-insertion",
  ]
  private static let sentinels =
    fileForbiddenValues + [
      "host-sentinel-ssh-secret-insertion.invalid",
      "username-sentinel-ssh-secret-insertion",
      "pane-sentinel-ssh-secret-insertion",
      "profile-sentinel-ssh-secret-insertion",
      "credential-sentinel-ssh-secret-insertion",
    ]
  private static let target = SSHSecretInsertionTarget(
    paneContentID: "pane-sentinel-ssh-secret-insertion",
    profileID: UUID(uuidString: "67d4e0d2-8b0a-4f59-a76d-321227d8b22b")!,
    processGeneration: SSHProcessGeneration(),
    purpose: .loginPassword,
    credentialID: SSHCredentialID(
      UUID(uuidString: "9d7c85b4-a5ec-40e4-8368-4434882a9adb")!))

  private static func containsSentinel(_ value: String) -> Bool {
    sentinels.contains(where: value.contains)
  }
}

private final class SSHSecretInsertionPrivacyDiagnosticCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [[String: String]] = []

  var values: [[String: String]] { lock.withLock { storage } }

  func record(_ fields: [String: String]) {
    lock.withLock { storage.append(fields) }
  }
}
