import IbudoCommands
import IbudoCore
import XCTest

@MainActor
final class LocalControlTransferApprovalTests: XCTestCase {
  private let request = LocalControlTransferApproval.Request(
    tool: "fixture", paths: ["/tmp/source1", "/tmp/source2"],
    paneID: PaneContentID("ssh-pane"), host: "example.test",
    destination: "/tmp/destination", policy: .skip)

  func testApprovalStartsOneCopyWithTheShownRequest() async throws {
    let id = UUID()
    var events: [String] = []
    let approval = LocalControlTransferApproval { shown, _ in
      XCTAssertEqual(shown.tool, self.request.tool)
      XCTAssertEqual(shown.host, self.request.host)
      events.append("approve")
      return true
    }
    let transferID = try await approval.start(request, matches: { true }) { approved in
      XCTAssertEqual(approved.paths, self.request.paths)
      XCTAssertEqual(approved.paneID, self.request.paneID)
      XCTAssertEqual(approved.destination, self.request.destination)
      XCTAssertEqual(approved.policy, self.request.policy)
      events.append("copy")
      return id
    }
    XCTAssertEqual(transferID, id)
    XCTAssertEqual(events, ["approve", "copy"])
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
    let address: [String: Any] = [
      "workspace": "workspace:base", "workspace_tab": "tab:tab-one-a",
      "pane": "pane:pane-one-a-1", "app_boot_id": fixture.identity.appBootID,
      "context_generation": fixture.identity.contextGeneration,
    ]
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
    XCTAssertEqual(accepted.data?["status"], .string("pending"))
    guard case .string(let id)? = accepted.data?["operation_id"] else {
      return XCTFail("Expected an operation ID")
    }
    let poll = LocalControlEndpointTests.request(
      intent: ["kind": "operation.status", "operation_id": id])
    var result = try await fixture.responseAsync(from: endpoint, request: poll)
    for _ in 0..<100 where result.data?["status"] == .string("pending") {
      try await Task.sleep(for: .milliseconds(10))
      result = try await fixture.responseAsync(from: endpoint, request: poll)
    }
    XCTAssertEqual(result.data?["status"], .string("failed"))
    XCTAssertEqual(result.data?["error"]?.objectValue?["code"], .string("approval_denied"))
  }

  private func assertRejected(
    _ code: LocalControlErrorCode, approval: LocalControlTransferApproval,
    matches: () -> Bool = { true }, file: StaticString = #filePath, line: UInt = #line
  ) async {
    do {
      _ = try await approval.start(request, matches: matches) { _ in
        XCTFail("Copy started", file: file, line: line)
        return nil
      }
      XCTFail("Expected \(code.rawValue)", file: file, line: line)
    } catch {
      XCTAssertEqual((error as? LocalControlRequestError)?.code, code, file: file, line: line)
    }
  }
}
