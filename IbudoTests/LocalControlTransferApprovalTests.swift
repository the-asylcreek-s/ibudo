import Foundation
import IbudoCommands
import IbudoCore
import IbudoTerminalRuntime
import XCTest

@MainActor
final class LocalControlTransferApprovalTests: XCTestCase {
  private let request = LocalControlTransferApproval.Request(
    tool: "fixture", paths: ["/tmp/source1", "/tmp/source2"],
    profileLabel: "Build machine", sshAddress: "builder@example.test:2222", paneTitle: "Deploy",
    destination: "/tmp/destination", policy: .skip)

  func testApprovalShowsRequestBeforeValidatingSession() async throws {
    var events: [String] = []
    let approval = LocalControlTransferApproval { shown, _ in
      XCTAssertEqual(shown.tool, self.request.tool)
      XCTAssertEqual(shown.profileLabel, self.request.profileLabel)
      XCTAssertEqual(shown.sshAddress, self.request.sshAddress)
      XCTAssertEqual(shown.paneTitle, self.request.paneTitle)
      XCTAssertEqual(shown.paths, self.request.paths)
      XCTAssertEqual(shown.destination, self.request.destination)
      XCTAssertEqual(shown.policy, self.request.policy)
      events.append("approve")
      return true
    }
    try await approval.authorize(request) {
      events.append("validate")
      return true
    }
    XCTAssertEqual(events, ["approve", "validate"])
  }

  func testReplacingSourceDuringApprovalCannotSendReplacementBytes() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("source.txt")
    try Data("first".utf8).write(to: source)
    var sent = Data()
    let transport = UploadPickerTransport(
      registry: TerminalRuntimeRegistry(adapter: HeadlessTerminalRuntimeAdapter()),
      copyFile: { source, _, _, _, _ in
        guard case .local(let file) = source else { throw SSHFileUploadError.sourceUnavailable }
        sent = try Data(contentsOf: file.url)
        return SSHFileUploadResult(
          outcome: .uploaded, basename: file.basename, path: "/remote/source.txt",
          bytes: Int64(sent.count))
      })
    let registry = try ActionRegistry.builtIns(sshActions: SSHActionHandlers(
      startTransfer: { request, _, _, _ in
        let transferID = try await LocalControlTransferApproval.startApprovedTransfer(
          sessionIsValid: { true }
        ) {
          let entries = try await transport.captureAndApproveLocalSources([source.path]) { shown in
            XCTAssertEqual(shown.map(\.path), [source.path])
            try Data("other".utf8).write(to: source, options: .atomic)
          }
          let errors = await transport.prepare(
            source: .local, destination: .local, path: folder.path, entries: entries)
          XCTAssertTrue(errors.isEmpty)
          _ = try await transport.copy(
            try XCTUnwrap(entries.first), to: folder.path, inFolder: false, policy: .skip,
            progress: { _ in }, finalizing: {})
          return UUID()
        }
        return .succeeded(ActionDispatchReceipt(
          actionID: request.id, details: ["transfer_id": .string(try XCTUnwrap(transferID).uuidString)]))
      }))
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint(dispatcher: ActionDispatcher(registry: registry))
    let intent: [String: Any] = [
      "kind": "action.run", "action_id": "transfer.start",
      "payload": ["source_paths": [source.path], "destination": "/tmp/dest",
                  "collision_policy": "skip"] as [String: Any],
    ]
    let accepted = try await fixture.responseAsync(
      from: endpoint,
      request: LocalControlEndpointTests.request(address: address(for: fixture), intent: intent))
    let result = try await operationResult(accepted, fixture: fixture, endpoint: endpoint)
    XCTAssertEqual(result.data?["status"], .string("failed"))
    XCTAssertEqual(result.data?["error"]?.objectValue?["code"], .string("approval_mismatch"))
    XCTAssertNil(result.data?["result"])
    XCTAssertTrue(sent.isEmpty)
  }

  func testApprovedStartupTranslatesHelperUnavailableAndPreservesTransportErrors() async {
    do {
      _ = try await LocalControlTransferApproval.startApprovedTransfer(sessionIsValid: { false }) {
        throw SSHFileUploadError.helperUnavailable
      }
      XCTFail("Expected an approval mismatch")
    } catch {
      XCTAssertEqual((error as? LocalControlRequestError)?.code, .approvalMismatch)
    }
    do {
      _ = try await LocalControlTransferApproval.startApprovedTransfer(sessionIsValid: { true }) {
        throw SSHFileUploadError.helperUnavailable
      }
      XCTFail("Expected helper unavailable")
    } catch {
      XCTAssertEqual(error as? SSHFileUploadError, .helperUnavailable)
    }
    do {
      _ = try await LocalControlTransferApproval.startApprovedTransfer(sessionIsValid: { true }) {
        throw SSHFileUploadError.protocolFailure
      }
      XCTFail("Expected a protocol failure")
    } catch {
      XCTAssertEqual(error as? SSHFileUploadError, .protocolFailure)
    }
  }

  func testUnavailablePresenterReturnsControlUnavailable() async {
    let approval = LocalControlTransferApproval { _, _ in
      throw LocalControlTransferApproval.unavailable
    }
    do {
      try await approval.authorize(request) {
        XCTFail("Validated after presentation failed")
        return true
      }
      XCTFail("Expected approval_unavailable")
    } catch let error as LocalControlRequestError {
      XCTAssertEqual(error.code, .controlUnavailable)
      XCTAssertEqual(error.diagnosticCode, "approval_unavailable")
    } catch {
      XCTFail("Unexpected error: \(error)")
    }
  }

  func testDenialDoesNotStartCopy() async {
    await assertRejected(.approvalDenied, approval: LocalControlTransferApproval { _, _ in false })
  }

  func testApprovalAtDeadlineDoesNotStartCopy() async {
    var clock = ContinuousClock().now
    let approval = LocalControlTransferApproval(now: { clock }) { _, deadline in
      clock = deadline
      return true
    }
    await assertRejected(.approvalExpired, approval: approval)
  }

  func testReplacedSessionDoesNotReceiveCopy() async {
    var session = UUID()
    let capturedSession = session
    let approval = LocalControlTransferApproval { _, _ in
      session = UUID()
      return true
    }
    await assertRejected(.approvalMismatch, approval: approval, matches: { session == capturedSession })
  }

  func testReplaceSocketRequestPollsForDenialAndRejectsTokens() async throws {
    let fixture = LocalControlEndpointFixture()
    let registry = try ActionRegistry.builtIns(sshActions: SSHActionHandlers(
      startTransfer: { _, _, _, _ in
        XCTAssertEqual(LocalControlTransferApproval.sourceTool, "tests")
        throw LocalControlRequestError(code: .approvalDenied)
      }))
    let endpoint = fixture.endpoint(dispatcher: ActionDispatcher(registry: registry))
    let address = address(for: fixture)
    var intent: [String: Any] = [
      "kind": "action.run", "action_id": "transfer.start_replace",
      "payload": ["source_paths": ["/tmp/source"], "destination": "/tmp/dest",
                  "collision_policy": "replace"] as [String: Any],
    ]
    intent["confirmation_token"] = UUID().uuidString
    let tokenResponse = try await fixture.responseAsync(
      from: endpoint, request: LocalControlEndpointTests.request(address: address, intent: intent))
    XCTAssertEqual(tokenResponse.error?.code, .approvalMismatch)

    intent.removeValue(forKey: "confirmation_token")
    let accepted = try await fixture.responseAsync(
      from: endpoint, request: LocalControlEndpointTests.request(address: address, intent: intent))
    let result = try await operationResult(accepted, fixture: fixture, endpoint: endpoint)
    XCTAssertEqual(result.data?["status"], .string("failed"))
    XCTAssertEqual(result.data?["error"]?.objectValue?["code"], .string("approval_denied"))
  }

  private func address(for fixture: LocalControlEndpointFixture) -> [String: Any] {
    [
      "workspace": "workspace:base", "workspace_tab": "tab:tab-one-a",
      "pane": "pane:pane-one-a-1", "app_boot_id": fixture.identity.appBootID,
      "context_generation": fixture.identity.contextGeneration,
    ]
  }

  private func operationResult(
    _ accepted: LocalControlResponse, fixture: LocalControlEndpointFixture,
    endpoint: LocalControlEndpoint
  ) async throws -> LocalControlResponse {
    XCTAssertEqual(accepted.data?["status"], .string("pending"))
    guard case .string(let id)? = accepted.data?["operation_id"] else {
      throw LocalControlRequestError(code: .operationNotFound)
    }
    let poll = LocalControlEndpointTests.request(
      intent: ["kind": "operation.status", "operation_id": id])
    var result = try await fixture.responseAsync(from: endpoint, request: poll)
    for _ in 0..<100 where result.data?["status"] == .string("pending") {
      try await Task.sleep(for: .milliseconds(10))
      result = try await fixture.responseAsync(from: endpoint, request: poll)
    }
    return result
  }

  private func assertRejected(
    _ code: LocalControlErrorCode, approval: LocalControlTransferApproval,
    matches: () -> Bool = { true }, file: StaticString = #filePath, line: UInt = #line
  ) async {
    do {
      try await approval.authorize(request, matches: matches)
      XCTFail("Expected \(code.rawValue)", file: file, line: line)
    } catch {
      XCTAssertEqual((error as? LocalControlRequestError)?.code, code, file: file, line: line)
    }
  }
}
