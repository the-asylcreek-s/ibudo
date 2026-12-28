import Foundation
import IbudoCore
import XCTest

@testable import IbudoServices

final class ServerGitServiceTests: XCTestCase {
  func testUnlimitedDiffOutputUsesTheServerStreamLimit() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    let runner = GitRemoteCommandRunner(server: service, binding: binding)
    for limit in [1024, 64 * 1024 * 1024, Int.max] {
      let result = await runner.run(
        GitCommandRequest(
          repoRoot: binding.repository.root, repositoryID: binding.repositoryID,
          arguments: ["diff", "--numstat"], timeout: 10,
          requestID: GitRequestID(UUID().uuidString), stdoutLimit: limit, stderrLimit: limit))
      XCTAssertTrue(result.succeeded)
    }
    let counts = await transport.counts()
    XCTAssertEqual(counts.stdoutLimits, [1024, 67_108_864, 67_108_864])
    XCTAssertEqual(counts.stderrLimits, [1024, 67_108_864, 67_108_864])
  }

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

  func testRejectedStartDoesNotLoseTheWorkflowOrQueryAMissingReceipt() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    let runner = GitRemoteCommandRunner(server: service, binding: binding)
    let queue = GitOperationQueue(operationScope: { context, operation in
      try await service.operation(context, execute: operation)
    })
    await transport.setMode(.startRejected)
    _ = try await queue.enqueue(Self.operation(binding)) { _ in
      let rejected = await runner.run(Self.request(binding, arguments: ["add", "--", "file"]))
      XCTAssertFalse(rejected.succeeded)
      XCTAssertFalse(rejected.didStart)
      XCTAssertFalse(rejected.outcomeUncertain)
      let next = await runner.run(Self.request(binding, arguments: ["status"]))
      XCTAssertTrue(next.succeeded)
      return GitOperationCompletion()
    }
    let counts = await transport.counts()
    XCTAssertEqual(counts.starts, 2)
    XCTAssertEqual(counts.statuses, 0)
    XCTAssertEqual(counts.cancels, 0)
    XCTAssertEqual(counts.acquires, 1)
    XCTAssertEqual(counts.releases, 1)
  }

  func testLostConnectionLeavesTheCommandRunning() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    await transport.setMode(.connectionLost)
    let result = await GitRemoteCommandRunner(server: service, binding: binding)
      .run(Self.request(binding, arguments: ["push"]))
    XCTAssertTrue(result.outcomeUncertain)
    let counts = await transport.counts()
    XCTAssertEqual(counts.starts, 1)
    XCTAssertEqual(counts.cancels, 0)
  }

  func testCancellingAChangeStopsItOnlyWhenItHasACancelAction() async throws {
    for hasCancelAction in [false, true] {
      let transport = GitServerStub()
      let service = ServerGitService(client: ServerServiceClient(transport: transport))
      let bindings = try await service.discover(path: "/server-only/repository")
      let binding = try XCTUnwrap(bindings.first)
      let runner = GitRemoteCommandRunner(server: service, binding: binding)
      let queue = GitOperationQueue(operationScope: { context, operation in
        try await service.operation(context, execute: operation)
      })
      // As in creating a pull request, whose push runs inside GitHub work.
      let change = Task {
        try await ServerGitOperationScope.$stopsWhenCancelled.withValue(hasCancelAction) {
          try await GitHubEnvironmentScope.withRepository(
            binding.repositoryID, backend: GitHubRemoteBackend(server: service, binding: binding)
          ) {
            _ = try await GitHubEnvironmentScope.current?.remoteContext()
            await transport.setMode(.disconnectsWhenCancelled)
            _ = try await queue.enqueue(Self.operation(binding)) { _ in
              _ = await runner.run(Self.request(binding, arguments: ["push"]))
              return GitOperationCompletion()
            }
          }
        }
      }
      while await transport.counts().statuses == 0 { try await Task.sleep(for: .milliseconds(2)) }
      change.cancel()
      _ = await change.result
      let counts = await transport.counts()
      XCTAssertEqual(counts.cancels, hasCancelAction ? 1 : 0)
      // Otherwise a start that arrives after the cancel would still run.
      XCTAssertEqual(counts.releasesBeforeCancel, hasCancelAction ? 1 : 0)
      XCTAssertEqual(counts.releases, 1)
    }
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
    XCTAssertEqual(counts.chunks.sorted(), [4_464, 32_768, 32_768])
    XCTAssertLessThan(counts.maxEnvelope, 64 * 1024)
  }

  func testDiscoveryRejectsNewBindingsAtCapacityAndClearsOnIdentityChange() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let active = try await service.discover(path: "/active")[0]
    await transport.setDiscoveryRoots((1..<4096).map { "/repo/\($0)" })
    let batch = try await service.discover(path: "/batch")
    XCTAssertEqual(batch.count, 4095)

    await transport.setDiscoveryRoots(["/new"])
    do {
      _ = try await service.discover(path: "/new")
      XCTFail("Discovery should reject new bindings at capacity")
    } catch let error as GitRemoteTransportError {
      XCTAssertEqual(error, .tooLarge)
    }
    XCTAssertTrue(service.isCurrent(active))
    XCTAssertFalse(service.hasCurrentBinding(for: GitRepositoryID(serverCanonicalRoot: "/new")))

    await transport.setMode(.epochChanged)
    let replacement = try await service.discover(path: "/new")[0]
    XCTAssertTrue(service.isCurrent(replacement))
    XCTAssertFalse(service.isCurrent(active))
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

  func testForgettingTheServerRetiresBindingsBeforeAnyCommandIsSent() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let old = try XCTUnwrap(bindings.first)
    service.forgetServer()
    XCTAssertFalse(service.isCurrent(old))
    let stale = await GitRemoteCommandRunner(server: service, binding: old)
      .run(Self.request(old, arguments: ["status"]))
    XCTAssertFalse(stale.succeeded)
    let sent = await transport.counts().starts
    XCTAssertEqual(sent, 0)
    let rebound = try await service.binding(for: old.repositoryID)
    XCTAssertTrue(service.isCurrent(rebound))
  }

  func testLeaseIsAskedForAgainWhenTheFirstReplyIsLost() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    let runner = GitRemoteCommandRunner(server: service, binding: binding)
    let queue = GitOperationQueue(operationScope: { context, operation in
      try await service.operation(context, execute: operation)
    })
    await transport.setMode(.acquireUnanswered)
    _ = try await queue.enqueue(Self.operation(binding)) { _ in
      let result = await runner.run(Self.request(binding, arguments: ["status"]))
      XCTAssertTrue(result.succeeded)
      return GitOperationCompletion()
    }
    let counts = await transport.counts()
    XCTAssertEqual(counts.acquires, 2)
    XCTAssertEqual(counts.leases, ["lease"])
  }

  func testLeaseGrantedToACancelledCallerIsReleased() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    let scope = ServerGitOperationScope(service: service, binding: binding, operationID: "cancelled")
    await transport.setMode(.acquireReplyHeld)
    let caller = Task { try await scope.lease() }
    while await transport.counts().acquires == 0 { try await Task.sleep(for: .milliseconds(2)) }
    caller.cancel()
    await transport.setMode(.normal)
    do {
      _ = try await caller.value
      XCTFail("A cancelled caller got the lease")
    } catch {}
    await scope.end()
    let counts = await transport.counts()
    XCTAssertEqual(counts.acquires, 1)
    XCTAssertEqual(counts.releases, 1)
  }

  func testLeaseSurvivesAnUnansweredRenewalButNotARejectedOne() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    let queue = GitOperationQueue(operationScope: { context, operation in
      try await service.operation(context, execute: operation)
    })
    _ = try await queue.enqueue(Self.operation(binding)) { _ in
      let scope = try XCTUnwrap(ServerGitOperationScope.current)
      _ = try await scope.lease()
      await transport.setMode(.renewUnanswered)
      await scope.renew()
      _ = try await scope.lease()
      await transport.setMode(.renewRejected)
      await scope.renew()
      do {
        _ = try await scope.lease()
        XCTFail("A lease the server rejected stayed usable")
      } catch {}
      return GitOperationCompletion()
    }
  }

  func testWatchStartsOverAfterAnUnansweredWaitAndAServerRestart() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let repositoryID = try XCTUnwrap(bindings.first).repositoryID
    for mode in [GitServerStub.Mode.watchUnanswered, .epochChanged] {
      let subscription = await service.startWatching(repositoryID, retryDelay: .milliseconds(1))
      await transport.setMode(mode)
      var items = subscription.items.makeAsyncIterator()
      // The gap may hide a change, so recovery asks for a full refresh.
      let item = await items.next()
      XCTAssertEqual(item, .signal(.droppedDetail))
      subscription.stop()
    }
  }

  func testWatchSendsItsScopeOnOpenAndOnEveryPoll() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let repositoryID = try XCTUnwrap(bindings.first).repositoryID
    for (scope, expected) in [(GitRepositoryWatchScope.metadata, "metadata"), (.all, nil)] {
      let before = await transport.counts().watchScopes.count
      let subscription = await service.startWatching(repositoryID, scope: scope, changePacing: .zero)
      while await transport.counts().watchScopes.count < before + 2 { await Task.yield() }
      subscription.stop()
      let sent = await transport.counts().watchScopes.dropFirst(before).prefix(2)
      XCTAssertEqual(Array(sent), [expected, expected])
    }
  }

  func testWatchStartsEvenWhenOpeningItGoesUnanswered() async throws {
    let transport = GitServerStub()
    let known = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await known.discover(path: "/server-only/repository")
    let repositoryID = try XCTUnwrap(bindings.first).repositoryID
    for mode in [GitServerStub.Mode.firstWatchUnanswered, .discoveryUnanswered] {
      // A service that has not bound the repository has to discover it first.
      let service = ServerGitService(client: ServerServiceClient(transport: transport))
      await transport.setMode(mode)
      let subscription = await service.startWatching(repositoryID, retryDelay: .milliseconds(1))
      guard case .started = subscription.startOutcome else {
        return XCTFail("A watch that could not open on \(mode) was given up")
      }
      var items = subscription.items.makeAsyncIterator()
      let item = await items.next()
      XCTAssertEqual(item, .signal(.droppedDetail))
      subscription.stop()
    }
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

  func testGitHubReadHoldsTheLeaseOnlyWhileAGitCommandRuns() async throws {
    let transport = GitServerStub()
    let service = ServerGitService(client: ServerServiceClient(transport: transport))
    let bindings = try await service.discover(path: "/server-only/repository")
    let binding = try XCTUnwrap(bindings.first)
    let backend = GitHubRemoteBackend(server: service, binding: binding)
    let runner = GitRemoteCommandRunner(server: service, binding: binding)
    try await GitHubEnvironmentScope.withRepository(
      binding.repositoryID, backend: backend, leasePurpose: .read
    ) {
      let result = await runner.run(Self.request(binding, arguments: ["remote"]))
      XCTAssertTrue(result.succeeded)
      let counts = await transport.counts()
      XCTAssertEqual(counts.acquires, 1)
      XCTAssertEqual(counts.releases, 1)
    }
    let counts = await transport.counts()
    XCTAssertEqual(counts.leases, ["", "lease", ""], "Only the git command between begin and end")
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
      } catch { XCTAssertEqual(error as? GitHubServiceError, .environmentUnavailable) }
    }
    let calls = await runner.calls
    XCTAssertEqual(calls, 1)
  }

  func testDiscoveryMapsMissingGitToATypedErrorAndOtherFailuresToUnavailable() async throws {
    for (mode, expected) in [
      (GitServerStub.Mode.discoveryMissingGit, GitRemoteTransportError.missingGit),
      (.discoveryStartFailed, .unavailable),
    ] {
      let transport = GitServerStub()
      await transport.setMode(mode)
      let service = ServerGitService(client: ServerServiceClient(transport: transport))
      do {
        _ = try await service.discover(path: "/server-only/repository")
        XCTFail("Expected discovery to fail")
      } catch { XCTAssertEqual(error as? GitRemoteTransportError, expected) }
    }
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

actor GitServerStub: ServerServiceTransport {
  enum Mode {
    case normal, lostReply, unknown, epochChanged, renewUnanswered, renewRejected, watchUnanswered
    case firstWatchUnanswered, discoveryUnanswered, acquireUnanswered, acquireReplyHeld
    case startRejected
    case discoveryMissingGit, discoveryStartFailed, connectionLost, disconnectsWhenCancelled
  }
  struct Counts: Sendable {
    var starts = 0
    var statuses = 0
    var cancels = 0
    var acks = 0
    var acquires = 0
    var releases = 0
    var releasesBeforeCancel = 0
    var leases: [String] = []
    var watchScopes: [String?] = []
    var chunks: [Int] = []
    var maxEnvelope = 0
    var stdoutLimits: [UInt64] = []
    var stderrLimits: [UInt64] = []
  }
  private let root: String
  private let serverID: String
  init(root: String = "/server-only/repository", serverID: String = "installation") {
    self.root = root
    self.serverID = serverID
  }
  private var mode = Mode.normal
  private var count = Counts()
  private var receipts: [String: Data] = [:]
  private var discoveryRoots: [String]?
  func setDiscoveryRoots(_ roots: [String]) { discoveryRoots = roots }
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
      if mode == .acquireUnanswered {
        mode = .normal
        throw ServerServiceError.disconnected
      }
      while mode == .acquireReplyHeld { try await Task.sleep(for: .milliseconds(2)) }
      result = ["lease": "lease"]
    case "git.lease.renew":
      if mode == .renewUnanswered { throw ServerServiceError.disconnected }
      if mode == .renewRejected { error = ["code": "lease_lost", "message": "lost"] }
      result = ["lease": "lease"]
    case "git.lease.release": count.releases += 1
    case "git.watch":
      count.watchScopes.append(payload["scope"] as? String)
      if mode == .firstWatchUnanswered {
        mode = .normal
        throw ServerServiceError.disconnected
      }
      if (payload["after"] as! [Any]).isEmpty == false {
        if mode == .watchUnanswered {
          mode = .normal
          throw ServerServiceError.disconnected
        }
        try await Task.sleep(for: .milliseconds(10))
      }
      result = ["after": [1], "changed": false, "droppedDetail": false]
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
      if discovery, mode == .discoveryMissingGit || mode == .discoveryStartFailed {
        value["exitCode"] = 127
        value["didStart"] = false
        value["code"] = mode == .discoveryMissingGit ? "missing_git" : "start_failed"
      }
      if discovery {
        value["repositories"] = (discoveryRoots ?? [root]).map { ["root": $0, "token": "repository"] }
      } else {
        count.starts += 1
        count.leases.append(payload["lease"] as? String ?? "")
        count.stdoutLimits.append((command["stdoutLimit"] as? NSNumber)?.uint64Value ?? 0)
        count.stderrLimits.append((command["stderrLimit"] as? NSNumber)?.uint64Value ?? 0)
      }
      if !discovery && mode == .startRejected {
        mode = .normal
        error = ["code": "busy", "message": "capacity exhausted"]
        break
      }
      result = [
        "state": "completed", "didStart": true, "result": value,
        "stdoutBytes": (discovery || github) ? 0 : 6, "stderrBytes": 0, "dataBytes": 0,
      ]
      receipts[payload["id"] as! String] = try JSONSerialization.data(withJSONObject: result)
      if !discovery
        && [.lostReply, .unknown, .connectionLost, .disconnectsWhenCancelled].contains(mode)
      {
        throw ServerServiceError.disconnected
      }
      if discovery && mode == .discoveryUnanswered { throw ServerServiceError.disconnected }
    case "git.command.status":
      count.statuses += 1
      if mode == .connectionLost { throw ServerServiceError.disconnected }
      if mode == .disconnectsWhenCancelled {
        try? await Task.sleep(for: .seconds(30))
        mode = .normal
        throw ServerServiceError.disconnected
      }
      if mode == .discoveryUnanswered {
        mode = .normal
        throw ServerServiceError.disconnected
      }
      let receipt = receipts[payload["id"] as! String]
      if mode == .unknown || receipt == nil {
        error = ["code": "unknown_operation", "message": "unknown"]
      } else {
        result =
          try JSONSerialization.jsonObject(with: receipt!)
          as! [String: Any]
      }
    case "git.command.page": result = ["data": Data("output".utf8).base64EncodedString()]
    case "git.command.ack": count.acks += 1
    case "git.command.cancel":
      count.cancels += 1
      count.releasesBeforeCancel = count.releases
    default: throw ServerServiceError.unsupported
    }
    var reply: [String: Any] = [
      "version": 1, "id": envelope["id"]!, "revision": 0,
      "identity": ["serverID": serverID, "epoch": mode == .epochChanged ? "new" : "epoch"],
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
