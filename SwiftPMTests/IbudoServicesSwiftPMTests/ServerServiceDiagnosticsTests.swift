import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

@Suite struct ServerServiceDiagnosticsTests {
  private struct Empty: Codable, Sendable {}

  @Test func failedOwnerReplyRecordsOnlyTypedEvidenceAndRequestCorrelation() async throws {
    let capture = FailureCapture()
    let transport = DiagnosticTransport(reject: true)
    let client = ServerServiceClient(transport: transport, recordFailure: capture.append)
    do {
      let _: ServerServiceResult<Empty> = try await client.execute(
        method: "PRIVATE_METHOD", payload: ["body": "PRIVATE_BODY"],
        identity: .init(serverID: "owner", epoch: "epoch"))
      Issue.record("Expected owner rejection")
    } catch {}
    let failure = try #require(capture.values.first)
    #expect(failure.method == "other")
    #expect(failure.code == "owner_rejected")
    #expect(failure.requestID == transport.requestID)
    #expect(failure.endedAt >= failure.startedAt)
    #expect(capture.values.count == 1)
  }

  @Test func successfulPollingDoesNotRecordFailure() async throws {
    let capture = FailureCapture()
    let client = ServerServiceClient(
      transport: DiagnosticTransport(reject: false), recordFailure: capture.append)
    let _: ServerServiceResult<Empty> = try await client.execute(
      method: "activity.history", payload: Empty(),
      identity: .init(serverID: "owner", epoch: "epoch"))
    #expect(capture.values.isEmpty)
  }

  @Test func publicValidationFailuresRetainRequestCorrelation() async throws {
    let capture = FailureCapture()
    let transport = DiagnosticTransport(reject: false)
    let client = ServerServiceClient(transport: transport, recordFailure: capture.append)
    do {
      _ = try await client.handshake(expectedServerID: "different-owner")
      Issue.record("Expected installation mismatch")
    } catch {}
    #expect(capture.values.last?.code == "stale_identity")
    #expect(capture.values.last?.requestID == transport.requestID)
    do {
      _ = try await client.waitForChanges(
        after: ServerChangeCursor(identity: .init(serverID: "owner", epoch: "epoch"), revision: 2))
      Issue.record("Expected regressing revision rejection")
    } catch {}
    #expect(capture.values.last?.code == "invalid_response")
    #expect(capture.values.last?.requestID == transport.requestID)
    #expect(capture.values.count == 2)
  }

  @Test func repeatedIdenticalFailuresAreCountedAndReportedOncePerInterval() {
    let clock = TestClock()
    let diagnostics = ServerServiceDiagnostics(repeatInterval: 60, now: clock.read)
    let capture = FailureCapture()
    diagnostics.bind(capture.append)
    let owner = ServerIdentity(serverID: "owner", epoch: "epoch")
    func fail(_ method: String = "server.info", error: Error = ServerServiceError.transport(61), owner: ServerIdentity? = owner) {
      diagnostics.record(
        ServerServiceFailure(
          method: method, requestID: UUID().uuidString, error: error, owner: owner, startedAt: Date()))
    }

    for _ in 0..<5 { fail() }
    #expect(capture.values.count == 1)
    #expect(capture.values[0].suppressedCount == 0)

    // Anything that differs is a new failure, not a repeat.
    fail("files.list")
    fail(error: ServerServiceError.timeout)
    fail(owner: ServerIdentity(serverID: "other", epoch: "epoch"))
    #expect(capture.values.count == 4)

    clock.advance(61)
    fail()
    #expect(capture.values.count == 5)
    #expect(capture.values[4].suppressedCount == 4)
    fail()
    #expect(capture.values.count == 5)
  }

  @Test func theCallsAndCodesOfNetworkConnectionsAreRecordedByName() {
    for code in [
      "network_unreachable", "wrong_code", "code_expired", "not_paired", "public_address",
      "saved_over_ssh", "name_too_long", "network_refused", "network_silent", "name_not_found",
      "not_ibudo",
    ] {
      for method in ["network.startPairing", "network.removeDevice"] {
        let failure = ServerServiceFailure(
          method: method, requestID: "request",
          error: ServerServiceError.remote(code: code, message: "PRIVATE_DETAIL"), owner: nil,
          startedAt: Date())
        #expect(failure.method == method)
        #expect(failure.code == code)
      }
    }
  }

  @Test func failureClassificationNeverUsesLocalizedErrorText() {
    let errors: [(Error, String)] = [
      (CancellationError(), "cancelled"), (ServerServiceError.staleIdentity, "stale_identity"),
      (ServerServiceError.timeout, "timeout"),
      (ServerServiceError.requestMismatch, "request_mismatch"),
      (ServerServiceError.remote(code: "too_large", message: "PRIVATE_DETAIL"), "too_large"),
      (
        ServerServiceError.remoteWithPhase(
          code: "ssh_failed", message: "PRIVATE_DETAIL", phase: "connect"),
        "ssh_failed"
      ),
      (NSError(domain: "PRIVATE_DOMAIN", code: 1), "transport_failed"),
    ]
    for (error, code) in errors {
      let failure = ServerServiceFailure(
        method: "files.read", requestID: "request", error: error, owner: nil, startedAt: Date())
      #expect(failure.code == code)
      #expect(failure.method == "files.read")
    }
  }
}

private final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current = Date(timeIntervalSince1970: 1_000)
  var read: @Sendable () -> Date { { [self] in lock.withLock { current } } }
  func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

private final class FailureCapture: @unchecked Sendable {
  private let lock = NSLock()
  private var failures: [ServerServiceFailure] = []
  var values: [ServerServiceFailure] { lock.withLock { failures } }
  func append(_ failure: ServerServiceFailure) { lock.withLock { failures.append(failure) } }
}

private final class DiagnosticTransport: ServerServiceTransport, @unchecked Sendable {
  let reject: Bool
  private let lock = NSLock()
  private var lastID: String?
  var requestID: String? { lock.withLock { lastID } }
  init(reject: Bool) { self.reject = reject }
  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let id = try #require(service["id"] as? String)
    lock.withLock { lastID = id }
    var response: [String: Any] = [
      "version": 1, "id": id, "identity": ["serverID": "owner", "epoch": "epoch"], "revision": 0,
    ]
    if reject {
      response["error"] = ["code": "PRIVATE_ERROR", "message": "PRIVATE_DETAIL"]
    } else if service["method"] as? String == "server.info" {
      response["result"] =
        ["hostname": "owner", "home": "/owner", "os": "darwin", "methods": []] as [String: Any]
    } else {
      response["result"] = [:] as [String: String]
    }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": response])
  }
}
