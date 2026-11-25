import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@MainActor
final class ServerActivityQuitTests: XCTestCase {
  func testQuitWaitsForOwnerToCommitPendingActivity() async throws {
    let transport = HoldingActivityTransport()
    let writer = ServerActivityWriter(
      service: ServerActivityService(
        client: ServerServiceClient(transport: transport),
        owner: ServerIdentity(serverID: "owner", epoch: "epoch")),
      onFailure: { method in XCTFail("Unexpected failure in \(method)") })
    let adapter = RecordingRuntimeMetadataTerminalAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      activityEventStore: writer, copyToPasteboard: { _ in },
      terminalRuntimeAdapterFactory: { _, _, _ in adapter })
    writer.submit(
      ActivityEventDraft(
        id: "quit-fixture", category: .system, eventType: "quit.fixture",
        severity: .info, status: .succeeded, summary: "Pending at quit"))

    let shutdownStarted = expectation(description: "Shutdown started")
    let earlyQuit = expectation(description: "Quit finished before the write committed")
    earlyQuit.isInverted = true
    let quit = runtime.applicationWillTerminate(onShutdownCommitted: { shutdownStarted.fulfill() })
    let reply = Task {
      let approved = await quit.value
      if !(await transport.committed) { earlyQuit.fulfill() }
      return approved
    }
    await fulfillment(of: [shutdownStarted], timeout: 2)
    await fulfillment(of: [earlyQuit], timeout: 0.1)
    await transport.release()
    let approved = await reply.value
    XCTAssertTrue(approved)
    let committed = await transport.committed
    XCTAssertTrue(committed)
  }
}

private actor HoldingActivityTransport: ServerServiceTransport {
  private var releaseWrite: CheckedContinuation<Void, Never>?
  private var isReleased = false
  private(set) var committed = false

  func release() {
    isReleased = true
    releaseWrite?.resume()
    releaseWrite = nil
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let call = try XCTUnwrap(envelope["service"] as? [String: Any])
    let id = try XCTUnwrap(call["id"] as? String)
    let payload = try XCTUnwrap(call["payload"] as? [String: Any])
    XCTAssertEqual(call["method"] as? String, "activity.append")
    if payload["id"] as? String == "quit-fixture" {
      if !isReleased { await withCheckedContinuation { releaseWrite = $0 } }
      committed = true
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "id": id, "version": 1, "revision": 1,
        "identity": ["serverID": "owner", "epoch": "epoch"], "result": [:] as [String: String],
      ],
    ])
  }
}
