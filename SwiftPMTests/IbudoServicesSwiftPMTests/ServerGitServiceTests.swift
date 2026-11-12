import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerGitServiceTests: XCTestCase {
  func testLostStartReplyQueriesReceiptWithoutReplayAndAcknowledgesPages() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    await transport.setMode(.lostReply)
    let runner = GitRemoteCommandRunner(server: service, binding: binding)
    let result = await runner.run(Self.request(binding, arguments: ["status"]))
    XCTAssertTrue(result.succeeded)
    XCTAssertEqual(result.stdout, Data("output".utf8))
    let counts = await transport.counts()
    XCTAssertEqual(counts.starts, 1)
    XCTAssertEqual(counts.statuses, 1)
    XCTAssertEqual(counts.acks, 2)
  }

  func testUnknownOutcomeStopsFollowingWorkflowCommand() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    await transport.setMode(.unknown)
    let runner = GitRemoteCommandRunner(server: service, binding: binding)
    let queue = GitOperationQueue(operationScope: { context, operation in
      try await service.operation(context, execute: operation)
    })
    _ = try await queue.enqueue(Self.operation(binding)) { _ in
      let first = await runner.run(Self.request(binding, arguments: ["add", "--", "file"]))
      XCTAssertTrue(first.outcomeUncertain)
      let second = await runner.run(
        Self.request(binding, arguments: ["commit", "-m", "must not run"]))
      XCTAssertFalse(second.didStart)
      return GitOperationCompletion()
    }
    let counts = await transport.counts()
    XCTAssertEqual(counts.starts, 1)
    XCTAssertEqual(counts.acquires, 1)
    XCTAssertEqual(counts.releases, 1)
  }

  func testWholeWorkflowSharesLeaseAndInputChunksStayBounded() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    let runner = GitRemoteCommandRunner(server: service, binding: binding)
    let queue = GitOperationQueue(operationScope: { context, operation in
      try await service.operation(context, execute: operation)
    })
    _ = try await queue.enqueue(Self.operation(binding)) { _ in
      let input = Data(repeating: 65, count: 70_000)
      let request = GitCommandRequest(
        repoRoot: binding.repository.root, repositoryID: binding.repositoryID,
        arguments: ["apply", "--cached"], standardInput: .data(input), timeout: 30,
        requestID: GitRequestID("apply"))
      let first = await runner.run(request)
      let second = await runner.run(Self.request(binding, arguments: ["status"]))
      XCTAssertTrue(first.succeeded)
      XCTAssertTrue(second.succeeded)
      return GitOperationCompletion()
    }
    let counts = await transport.counts()
    XCTAssertEqual(counts.acquires, 1)
    XCTAssertEqual(counts.releases, 1)
    XCTAssertEqual(counts.leases, ["lease", "lease"])
    XCTAssertEqual(counts.chunks, [32_768, 32_768, 4_464])
    XCTAssertLessThan(counts.maxEnvelope, 64 * 1024)
  }

  func testEpochChangeInvalidatesServerBinding() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    await transport.setMode(.epochChanged)
    let result = await GitRemoteCommandRunner(server: service, binding: binding)
      .run(Self.request(binding, arguments: ["status"]))
    XCTAssertFalse(result.succeeded)
    XCTAssertFalse(service.isCurrent(binding))
  }

  func testGitHubReadWorkflowSharesServerLeaseAcrossParallelCommands() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    let backend = GitHubRemoteBackend(server: service, binding: binding)
    let runner = GitRemoteCommandRunner(server: service, binding: binding)
    try await GitHubEnvironmentScope.withRepository(binding.repositoryID, backend: backend) {
      let context = try await GitHubEnvironmentScope.current!.remoteContext()
      XCTAssertEqual(context, "github-context")
      async let first = runner.run(Self.request(binding, arguments: ["status"]))
      async let second = runner.run(Self.request(binding, arguments: ["remote"]))
      let results = await [first, second]
      XCTAssertTrue(results.allSatisfy(\.succeeded))
    }
    let counts = await transport.counts()
    XCTAssertEqual(counts.acquires, 1)
    XCTAssertEqual(counts.releases, 1)
  }

  func testGitHubResolutionPreservesServerRootWhenViewerSymlinkDiffers() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let destination = base.appendingPathComponent("viewer-target")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let alias = base.appendingPathComponent("server-root")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: destination)
    let root = GitRepositoryPath.lexicalRoot(alias.path)
    let transport = GitServerStub(root: root)
    let server = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await server.discover(path: root)
    let binding = try XCTUnwrap(bindings.first)
    XCTAssertEqual(binding.repositoryID.root, root)
    XCTAssertNotEqual(GitRepositoryID(root: root).root, root)
    let encoded = try JSONEncoder().encode(binding.repositoryID)
    XCTAssertEqual(try JSONDecoder().decode(GitRepositoryID.self, from: encoded).root, root)
    let runner = ServerIdentityCheckingRunner(repositoryID: binding.repositoryID)
    let service = GitHubService(
      gitRunner: runner, environmentResolver: ForbiddenServerEnvironment())
    await GitHubEnvironmentScope.withRepository(
      binding.repositoryID,
      backend: GitHubRemoteBackend(server: server, binding: binding)
    ) {
      do {
        _ = try await service.resolveRepository(at: root)
        XCTFail("Expected discovery sentinel refusal")
      } catch { XCTAssertEqual(error as? GitHubServiceError, .repositoryUnresolved) }
    }
    let calls = await runner.calls
    XCTAssertEqual(calls, 1)
  }

  private static func request(_ binding: ServerGitRepositoryBinding, arguments: [String])
    -> GitCommandRequest
  {
    GitCommandRequest(
      repoRoot: binding.repository.root, repositoryID: binding.repositoryID,
      arguments: arguments, timeout: 30, requestID: GitRequestID(UUID().uuidString))
  }
  private static func operation(_ binding: ServerGitRepositoryBinding) -> GitOperationRequest {
    GitOperationRequest(
      operationID: GitOperationID(UUID().uuidString), family: .stage,
      repoRoot: binding.repository.root, repositoryID: binding.repositoryID)
  }
}

private actor GitServerStub: ServerServiceTransport {
  enum Mode { case normal, lostReply, unknown, epochChanged }
  struct Counts: Sendable {
    var starts = 0
    var statuses = 0
    var acks = 0
    var acquires = 0
    var releases = 0
    var leases: [String] = []
    var chunks: [Int] = []
    var maxEnvelope = 0
  }
  private let root: String
  init(root: String = "/server-only/repository") { self.root = root }
  private var mode = Mode.normal
  private var count = Counts()
  private var receipts: [String: Data] = [:]
  func setMode(_ mode: Mode) { self.mode = mode }
  func counts() -> Counts { count }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    count.maxEnvelope = max(count.maxEnvelope, request.count)
    let outer = try JSONSerialization.jsonObject(with: request) as! [String: Any]
    let envelope = outer["service"] as! [String: Any]
    let payload = envelope["payload"] as! [String: Any]
    let method = envelope["method"] as! String
    var result: [String: Any] = [:]
    var error: [String: String]?
    switch method {
    case "server.info":
      result = [
        "hostname": "host", "home": "/home/owner", "os": "darwin", "methods": ["git.command.start"],
      ]
    case "git.lease.acquire":
      count.acquires += 1
      result = ["lease": "lease"]
    case "git.lease.renew": result = ["lease": "lease"]
    case "git.lease.release": count.releases += 1
    case "git.command.input":
      count.chunks.append(Data(base64Encoded: payload["data"] as! String)!.count)
    case "git.command.start":
      let command = payload["request"] as! [String: Any]
      let discovery = command["method"] as? String == "git.discover"
      let github = (command["method"] as? String)?.hasPrefix("github.") == true
      var value: [String: Any] = [
        "exitCode": 0, "didStart": true, "timedOut": false,
        "cancelled": false, "stdoutTruncated": false, "stderrTruncated": false,
      ]
      if github { value["context"] = "github-context" }
      if discovery {
        value["repositories"] = [["root": root, "token": "repository"]]
      } else {
        count.starts += 1
        count.leases.append(payload["lease"] as? String ?? "")
      }
      result = [
        "state": "completed", "didStart": true, "result": value,
        "stdoutBytes": (discovery || github) ? 0 : 6, "stderrBytes": 0, "dataBytes": 0,
      ]
      receipts[payload["id"] as! String] = try JSONSerialization.data(withJSONObject: result)
      if !discovery && (mode == .lostReply || mode == .unknown) {
        throw ServerServiceError.disconnected
      }
    case "git.command.status":
      count.statuses += 1
      if mode == .unknown {
        error = ["code": "unknown_operation", "message": "unknown"]
      } else {
        result =
          try JSONSerialization.jsonObject(with: receipts[payload["id"] as! String]!)
          as! [String: Any]
      }
    case "git.command.page": result = ["data": Data("output".utf8).base64EncodedString()]
    case "git.command.ack": count.acks += 1
    case "git.command.cancel": break
    default: throw ServerServiceError.unsupported
    }
    var reply: [String: Any] = [
      "version": 1, "id": envelope["id"]!, "revision": 0,
      "identity": ["serverID": "installation", "epoch": mode == .epochChanged ? "new" : "epoch"],
    ]
    if let error { reply["error"] = error } else { reply["result"] = result }
    return try JSONSerialization.data(withJSONObject: ["type": "service", "service": reply])
  }
}

private actor ServerIdentityCheckingRunner: GitCommandRunning {
  let repositoryID: GitRepositoryID
  var calls = 0
  init(repositoryID: GitRepositoryID) { self.repositoryID = repositoryID }
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    calls += 1
    XCTAssertEqual(request.repositoryID, repositoryID)
    XCTAssertEqual(GitHubEnvironmentScope.current?.repositoryID, repositoryID)
    XCTAssertNotNil(GitHubEnvironmentScope.current?.remoteBackend?.server)
    return GitCommandResult(
      stdout: Data(), stderr: Data(), exitCode: 1,
      commandSummary: "sentinel", didStart: false)
  }
}
private struct ForbiddenServerEnvironment: RepositoryEnvironmentResolving {
  func resolve(root: String) async throws -> [String: String] {
    XCTFail("Server GitHub resolved the viewer environment")
    throw GitHubHTTPFailure.environmentUnavailable
  }
}
