import Foundation
@testable import IbudoCore
import IbudoServices
import Testing

@Suite struct GitRemoteCommandRunnerSwiftPMTests {
  @Test func preservesArgumentsInputEnvironmentLimitsAndStartCallback() async throws {
    let fixture = try Fixture()
    let transport = RecordingGitTransport()
    let runner = fixture.runner(transport)
    let input = Data([0, 1, 255])
    let starts = AsyncStream<Void>.makeStream()
    let result = await runner.run(GitCommandRequest(
      repoRoot: runner.repositoryID.root, repositoryID: runner.repositoryID,
      arguments: ["apply", "--reverse"], environmentOverrides: ["LC_ALL": "C"],
      standardInput: .data(input), timeout: 4, requestID: GitRequestID("correlation"),
      stdoutLimit: .max, stderrLimit: 1234
    )) { starts.continuation.yield(()) }
    #expect(result.succeeded)
    #expect(result.didStart)
    #expect(!result.outcomeUncertain)
    let request = try #require(await transport.request)
    #expect(request.root == fixture.binding.root)
    #expect(request.repository == fixture.binding.token)
    #expect(request.arguments == ["apply", "--reverse"])
    #expect(request.environment == ["LC_ALL": "C"])
    #expect(request.stdoutLimit == UInt64(Int.max))
    #expect(request.stderrLimit == 1234)
    #expect(request.timeoutMS == 4000)
    #expect(request.correlationID == "correlation")
    #expect(await transport.input == input)
    #expect(await transport.receipt == fixture.receipt)
    starts.continuation.finish()
    var observed = 0
    for await _ in starts.stream { observed += 1 }
    #expect(observed == 1)
  }

  @Test(arguments: [false, true]) func disconnectedResultRemainsUncertain(didStart: Bool) async throws {
    let fixture = try Fixture()
    let transport = RecordingGitTransport(error: .interrupted(didStart: didStart, dispatched: true))
    let runner = fixture.runner(transport)
    let result = await runner.run(GitCommandRequest(
      repoRoot: runner.repositoryID.root, repositoryID: runner.repositoryID,
      arguments: ["commit", "-m", "message"], timeout: 1, requestID: GitRequestID("uncertain")))
    #expect(result.outcomeUncertain)
    #expect(result.didStart == didStart)
    #expect(!result.succeeded)
  }

  @Test func endpointMismatchNeverDispatchesAndInheritedInputIsClosed() async throws {
    let fixture = try Fixture()
    let transport = RecordingGitTransport()
    let runner = fixture.runner(transport)
    let rejected = await runner.run(GitCommandRequest(
      repoRoot: runner.repositoryID.root, arguments: ["status"],
      timeout: 1, requestID: GitRequestID("wrong-host")))
    #expect(!rejected.didStart)
    #expect(await transport.request == nil)
    _ = await runner.run(GitCommandRequest(
      repoRoot: runner.repositoryID.root, repositoryID: runner.repositoryID,
      arguments: ["status"], standardInput: .inherit,
      timeout: 1, requestID: GitRequestID("closed-input")))
    #expect(await transport.input.isEmpty)
    #expect(await transport.request?.inputBytes == 0)
  }

  @Test(arguments: [false, true]) func discoveryUsesVerifiedRootsForAliasedCWD(enclosing: Bool) async throws {
    let fixture = try Fixture(path: enclosing ? "/alias/alpha/src" : "/alias")
    let roots = enclosing ? ["/canonical/alpha"] : ["/canonical/zulu", "/canonical/alpha"]
    let transport = RecordingGitTransport(discoveredRoots: roots)
    let backend = GitRemoteRepositoryDiscoveryBackend(receipt: fixture.receipt, transport: transport)
    let context = GitRepositoryDiscoveryContext(
      path: try #require(fixture.receipt.terminalTarget.path), endpoint: fixture.receipt.endpoint)
    let selected = GitRepositoryID(root: roots[0], endpoint: context.endpoint)
    let result = try await GitRepositoryDiscoveryService(backend: backend).discover(
      in: context, selection: GitRepositoryDiscoverySelection(context: context, repositoryID: selected),
      requestID: GitRequestID("aliased-cwd"))
    #expect(result.repositories.map(\.root) == roots.sorted())
    #expect(result.selectedRepositoryID == selected)
    #expect(await backend.binding(for: selected)?.root == selected.root)
    #expect(await transport.request?.cwd == fixture.receipt.terminalTarget.path)
  }

  @Test func discoveryReportsMissingGitOnTheRemote() async throws {
    let fixture = try Fixture()
    let backend = GitRemoteRepositoryDiscoveryBackend(
      receipt: fixture.receipt, transport: RecordingGitTransport(resultCode: "missing_git"))
    let context = GitRepositoryDiscoveryContext(
      path: try #require(fixture.receipt.terminalTarget.path), endpoint: fixture.receipt.endpoint)
    await #expect(throws: GitRemoteTransportError.missingGit) {
      try await backend.verifiedRepositories(in: context, requestID: GitRequestID("no-git"))
    }
    await #expect(throws: GitRemoteTransportError.missingGit) {
      try await backend.bindCapturedRepository(
        GitRepositoryID(root: "/project", endpoint: context.endpoint),
        requestID: GitRequestID("no-git"))
    }
  }

  private struct Fixture {
    let receipt: GitRemoteExecutionReceipt
    let binding = GitRemoteRepositoryBinding(root: "/project", token: "verified")
    init(path: String = "/project") throws {
      let profile = try SSHProfileEditableDraft(displayName: "fixture", address: "fixture.invalid")
        .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
      let endpoint = GitRepositoryEndpoint.ssh(try SSHPaneLaunchIdentity(profile: profile))
      let target = TerminalContextTarget(
        locality: .remote, paneContentID: "git-test", cwdSource: .sshRemote, path: path,
        remoteConnectionGeneration: .init(), remoteCapabilitySessionID: "session",
        remoteSession: nil, remoteTool: nil, registrationGeneration: nil, localToolInstanceID: nil)
      receipt = try #require(GitRemoteExecutionReceipt(endpoint: endpoint, terminalTarget: target))
    }
    func runner(_ transport: any GitRemoteTransporting) -> GitRemoteCommandRunner {
      GitRemoteCommandRunner(transport: transport, receipt: receipt, binding: binding)
    }
  }
}

private actor RecordingGitTransport: GitRemoteTransporting {
  let error: GitRemoteTransportError?
  let discoveredRoots: [String]?
  let resultCode: String?
  private(set) var request: GitRemoteRequest?
  private(set) var receipt: GitRemoteExecutionReceipt?
  private(set) var input = Data()

  init(
    error: GitRemoteTransportError? = nil, discoveredRoots: [String]? = nil,
    resultCode: String? = nil
  ) {
    self.error = error
    self.discoveredRoots = discoveredRoots
    self.resultCode = resultCode
  }

  func performGit(
    _ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data,
    onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    self.request = request
    self.receipt = receipt
    self.input = input
    if let error { throw error }
    if let resultCode {
      let payload: [String: Any] = [
        "code": resultCode, "exitCode": 127, "didStart": false, "timedOut": false,
        "cancelled": false, "stdoutTruncated": false, "stderrTruncated": false,
      ]
      let result = try JSONDecoder().decode(
        GitRemoteResult.self, from: JSONSerialization.data(withJSONObject: payload))
      return GitRemoteResponse(result: result)
    }
    if let discoveredRoots {
      let payload: [String: Any] = [
        "exitCode": 0, "didStart": false, "timedOut": false, "cancelled": false,
        "stdoutTruncated": false, "stderrTruncated": false,
        "repositories": discoveredRoots.map { ["root": $0, "token": $0] },
      ]
      let result = try JSONDecoder().decode(GitRemoteResult.self, from: JSONSerialization.data(withJSONObject: payload))
      return GitRemoteResponse(result: result)
    }
    onStart()
    let result = try JSONDecoder().decode(GitRemoteResult.self, from: Data(
      #"{"exitCode":0,"didStart":true,"timedOut":false,"cancelled":false,"stdoutTruncated":false,"stderrTruncated":false}"#.utf8))
    return GitRemoteResponse(result: result)
  }
}
