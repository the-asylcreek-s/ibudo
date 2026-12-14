import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerGitInlineTests: XCTestCase {
  func testSmallReadFinishesInOneRoundTrip() async throws {
    let (runner, binding, wire, _) = try await fixture(.inline)
    let result = await runner.run(Self.request(binding, ["rev-parse", "HEAD"]))
    XCTAssertTrue(result.succeeded)
    XCTAssertEqual(result.stdout, Data("inline".utf8))
    let counts = await wire.counts()
    XCTAssertEqual(counts.starts, 1)
    XCTAssertEqual(counts.inlineRequested, [true])
    XCTAssertEqual(counts.statuses + counts.pages + counts.acks, 0)
  }

  func testInlineReplyWithNullEmptyStreamsFinishesInOneRoundTrip() async throws {
    let (runner, binding, wire, _) = try await fixture(.inlineNullEmptyStreams)
    let result = await runner.run(Self.request(binding, ["rev-parse", "HEAD"]))
    XCTAssertTrue(result.succeeded)
    XCTAssertEqual(result.stdout, Data("inline".utf8))
    XCTAssertTrue(result.stderr.isEmpty)
    let counts = await wire.counts()
    XCTAssertEqual(counts.starts, 1)
    XCTAssertEqual(counts.statuses + counts.pages + counts.acks, 0)
  }

  func testServerIgnoringInlineKeepsStatusPageAck() async throws {
    let (runner, binding, wire, _) = try await fixture(.legacy)
    let result = await runner.run(Self.request(binding, ["rev-parse", "HEAD"]))
    XCTAssertTrue(result.succeeded)
    XCTAssertEqual(result.stdout, Data(repeating: 1, count: 6))
    let counts = await wire.counts()
    XCTAssertEqual(counts.starts, 1)
    XCTAssertEqual(counts.pages, 1)
    XCTAssertEqual(counts.acks, 1)
  }

  func testMutationUnderWorkflowLeaseDoesNotAskForInline() async throws {
    let (runner, binding, wire, service) = try await fixture(.inline)
    let queue = GitOperationQueue(operationScope: { context, operation in
      try await service.operation(context, execute: operation)
    })
    _ = try await queue.enqueue(
      GitOperationRequest(
        operationID: GitOperationID(UUID().uuidString), family: .stage,
        repoRoot: binding.repository.root, repositoryID: binding.repositoryID)
    ) { _ in
      let result = await runner.run(Self.request(binding, ["add", "--", "file"]))
      XCTAssertTrue(result.succeeded)
      return GitOperationCompletion()
    }
    let counts = await wire.counts()
    XCTAssertEqual(counts.inlineRequested, [false])
    XCTAssertEqual(counts.pages, 1)
  }

  func testLargeOutputPagesArePipelinedAndKeepOrder() async throws {
    let (runner, binding, wire, _) = try await fixture(.paged(1_300_000))
    let result = await runner.run(Self.request(binding, ["diff"]))
    XCTAssertTrue(result.succeeded)
    XCTAssertEqual(result.stdout.count, 1_300_000)
    let page = 512 * 1024
    XCTAssertEqual(result.stdout[0], 1)
    XCTAssertEqual(result.stdout[page], 2)
    XCTAssertEqual(result.stdout[2 * page], 3)
    XCTAssertEqual(result.stdout.last, 3)
    let counts = await wire.counts()
    XCTAssertEqual(counts.pages, 3)
    XCTAssertGreaterThan(counts.maxPagesInFlight, 1)
    XCTAssertLessThanOrEqual(counts.maxPagesInFlight, 4)
    XCTAssertEqual(counts.acks, 1)
  }

  func testInputChunksPipelineBehindTheFirstOne() async throws {
    let (runner, binding, wire, _) = try await fixture(.inline)
    let input = Data((0..<200_000).map { UInt8($0 % 251) })
    let result = await runner.run(
      GitCommandRequest(
        repoRoot: binding.repository.root, repositoryID: binding.repositoryID,
        arguments: ["hash-object", "--stdin"], standardInput: .data(input), timeout: 30,
        requestID: GitRequestID(UUID().uuidString)))
    XCTAssertTrue(result.succeeded)
    let counts = await wire.counts()
    XCTAssertEqual(counts.inputOffsets.first, 0, "The first chunk creates the server buffer")
    XCTAssertEqual(
      counts.inputOffsets.sorted(), Array(stride(from: 0, to: input.count, by: 32_768)))
    XCTAssertGreaterThan(counts.maxInputsInFlight, 1)
    XCTAssertLessThanOrEqual(counts.maxInputsInFlight, 4)
    var rebuilt = Data(count: input.count)
    for (offset, bytes) in counts.inputChunks { rebuilt.replaceSubrange(offset..<offset + bytes.count, with: bytes) }
    XCTAssertEqual(rebuilt, input)
  }

  func testLegacyServerWithoutUnorderedInputReceivesChunksInOrder() async throws {
    let (runner, binding, wire, _) = try await fixture(.legacy)
    let input = Data((0..<200_000).map { UInt8($0 % 251) })
    let result = await runner.run(
      GitCommandRequest(
        repoRoot: binding.repository.root, repositoryID: binding.repositoryID,
        arguments: ["hash-object", "--stdin"], standardInput: .data(input), timeout: 30,
        requestID: GitRequestID(UUID().uuidString)))
    XCTAssertTrue(result.succeeded)
    let counts = await wire.counts()
    XCTAssertEqual(counts.inputOffsets, Array(stride(from: 0, to: input.count, by: 32_768)))
    XCTAssertEqual(counts.maxInputsInFlight, 1)
  }

  private func fixture(_ mode: InlineWire.Mode) async throws -> (
    GitRemoteCommandRunner, ServerGitRepositoryBinding, InlineWire, ServerGitService
  ) {
    let wire = InlineWire(mode: mode)
    let service = ServerGitService(client: ServerServiceClient(transport: wire))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    await wire.resetCounts()
    return (GitRemoteCommandRunner(server: service, binding: binding), binding, wire, service)
  }

  private static func request(_ binding: ServerGitRepositoryBinding, _ arguments: [String])
    -> GitCommandRequest
  {
    GitCommandRequest(
      repoRoot: binding.repository.root, repositoryID: binding.repositoryID,
      arguments: arguments, timeout: 30, requestID: GitRequestID(UUID().uuidString))
  }
}

private actor InlineWire: ServerServiceTransport {
  enum Mode {
    case inline, inlineNullEmptyStreams, legacy
    case paged(Int)
  }
  struct Counts {
    var starts = 0
    var statuses = 0
    var pages = 0
    var acks = 0
    var inlineRequested: [Bool] = []
    var inputOffsets: [Int] = []
    var inputChunks: [Int: Data] = [:]
    var maxPagesInFlight = 0
    var maxInputsInFlight = 0
  }
  private let mode: Mode
  private var count = Counts()
  private var pagesInFlight = 0
  private var inputsInFlight = 0
  private var receipts: [String: [String: Any]] = [:]
  init(mode: Mode) { self.mode = mode }
  func counts() -> Counts { count }
  func resetCounts() { count = Counts() }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let outer = try JSONSerialization.jsonObject(with: request) as! [String: Any]
    let envelope = outer["service"] as! [String: Any]
    let payload = envelope["payload"] as! [String: Any]
    let method = envelope["method"] as! String
    var result: [String: Any] = [:]
    switch method {
    case "server.info":
      result = ["hostname": "host", "home": "/home", "os": "darwin", "methods": ["git.command.start"]]
    case "git.lease.acquire": result = ["lease": "lease"]
    case "git.lease.renew": result = ["lease": "lease"]
    case "git.lease.release": break
    case "git.command.input":
      let offset = payload["offset"] as! Int
      let chunk = Data(base64Encoded: payload["data"] as! String)!
      if case .legacy = mode {
        let expected = count.inputChunks.values.reduce(0) { $0 + $1.count }
        if offset != expected {
          let errReply: [String: Any] = [
            "version": 1, "id": envelope["id"]!, "revision": 0,
            "identity": ["serverID": "installation", "epoch": "epoch"],
            "error": ["code": "invalid_request", "message": "out of order"],
          ]
          return try JSONSerialization.data(withJSONObject: ["type": "service", "service": errReply])
        }
      }
      count.inputOffsets.append(offset)
      count.inputChunks[offset] = chunk
      inputsInFlight += 1
      count.maxInputsInFlight = max(count.maxInputsInFlight, inputsInFlight)
      try await Task.sleep(for: .milliseconds(20))
      inputsInFlight -= 1
      if case .legacy = mode {
        result = ["bytes": count.inputChunks.values.reduce(0) { $0 + $1.count }]
      } else {
        result = [
          "bytes": count.inputChunks.values.reduce(0) { $0 + $1.count },
          "unorderedInput": true,
        ]
      }
    case "git.command.start":
      let command = payload["request"] as! [String: Any]
      let discovery = command["method"] as? String == "git.discover"
      var value: [String: Any] = [
        "exitCode": 0, "didStart": true, "timedOut": false, "cancelled": false,
        "stdoutTruncated": false, "stderrTruncated": false,
      ]
      if discovery {
        value["repositories"] = [["root": "/server-only/repository", "token": "repository"]]
        result = [
          "state": "completed", "didStart": true, "result": value, "stdoutBytes": 0,
          "stderrBytes": 0, "dataBytes": 0,
        ]
        break
      }
      count.starts += 1
      count.inlineRequested.append(payload["inline"] as? Bool ?? false)
      var total = 6
      if case .paged(let bytes) = mode { total = bytes }
      result = [
        "state": "completed", "didStart": true, "result": value, "stdoutBytes": total,
        "stderrBytes": 0, "dataBytes": 0,
      ]
      if case .inline = mode, payload["inline"] as? Bool == true {
        result["inline"] = true
        result["stdoutBytes"] = 6
        result["stdout"] = Data("inline".utf8).base64EncodedString()
        result["stderr"] = ""
        result["data"] = ""
      } else if case .inlineNullEmptyStreams = mode, payload["inline"] as? Bool == true {
        result["inline"] = true
        result["stdoutBytes"] = 6
        result["stdout"] = Data("inline".utf8).base64EncodedString()
        result["stderr"] = NSNull()
        result["data"] = NSNull()
      }
      receipts[payload["id"] as! String] = result
    case "git.command.status":
      count.statuses += 1
      result = receipts[payload["id"] as! String]!
    case "git.command.page":
      count.pages += 1
      pagesInFlight += 1
      count.maxPagesInFlight = max(count.maxPagesInFlight, pagesInFlight)
      let page = payload["page"] as! Int
      let total = receipts[payload["id"] as! String]!["stdoutBytes"] as! Int
      // Later pages answer first, so only the ordered join keeps the bytes straight.
      try await Task.sleep(for: .milliseconds(max(1, 30 - page * 10)))
      pagesInFlight -= 1
      let length = min(512 * 1024, total - page * 512 * 1024)
      result = ["data": Data(repeating: UInt8(page + 1), count: length).base64EncodedString()]
    case "git.command.ack": count.acks += 1
    case "git.command.cancel": break
    default: throw ServerServiceError.unsupported
    }
    let reply: [String: Any] = [
      "version": 1, "id": envelope["id"]!, "revision": 0,
      "identity": ["serverID": "installation", "epoch": "epoch"], "result": result,
    ]
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }
}
