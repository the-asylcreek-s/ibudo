import Foundation
@testable import IbudoCore
@testable import IbudoServices
import Testing

@Suite struct GitRepositoryServiceBundleSwiftPMTests {
  @Test func remoteServicesUseBoundIdentityFilesMarkersAndStashInput() async throws {
    let fixture = try ServiceRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: fixture.url) }
    try await fixture.git(["init", "--initial-branch=main"])
    try await fixture.git(["config", "user.email", "fixture@example.invalid"])
    try await fixture.git(["config", "user.name", "Fixture"])
    try fixture.write("tracked.txt", Data("initial\n".utf8))
    try await fixture.git(["add", "--all"])
    try await fixture.git(["commit", "-m", "Initial"])
    try fixture.write("tracked.txt", Data("changed\n".utf8))
    try fixture.write("new.txt", Data("remote text\nsecond\n".utf8))
    try fixture.write("binary.bin", Data([1, 0, 2]))
    try FileManager.default.createSymbolicLink(
      atPath: fixture.url.appendingPathComponent("link").path, withDestinationPath: "tracked.txt")

    let context = try ServiceRemoteContext(root: "/remote/not-on-this-host")
    let transport = ServiceFixtureTransport(localID: fixture.id)
    let store = GitRepositoryStore()
    let bundle = try context.bundle(transport: transport, store: store)
    let refreshed = await bundle.refresh.refresh(repoRoot: context.id.root)
    #expect(refreshed.error == nil)
    let snapshot = try #require(refreshed.snapshot)
    #expect(snapshot.repositoryID == context.id)
    #expect(await store.model(for: GitRepositoryID(root: context.id.root)) == nil)
    #expect(await store.model(for: context.id)?.currentSnapshot.repositoryID == context.id)

    let loader = GitUntrackedDiffLoader(files: bundle.files)
    let text = try await loader.load(repositoryID: context.id, path: "new.txt", generation: 1, fileIndex: 0)
    #expect(text.stats.additions == 2)
    #expect(text.hunks?.first?.lines.first?.content == "remote text")
    let binary = try await loader.load(repositoryID: context.id, path: "binary.bin", generation: 1, fileIndex: 1)
    #expect(binary.fallback == .metadataOnly(reason: "binary"))
    let link = try await loader.load(repositoryID: context.id, path: "link", generation: 1, fileIndex: 2)
    #expect(link.fallback == .metadataOnly(reason: "symlink"))
    #expect(try await loader.statistics(repositoryID: context.id, path: "new.txt").additions == 2)

    let diff = try await bundle.changesDiff.acquire(GitChangesDiffRequest(
      repoRoot: context.id.root, repositoryID: context.id, paneContentID: "diff",
      requestID: GitRequestID("changes"), documentID: "changes", generation: 1,
      sourceMode: .workingTree, workingTree: snapshot.workingTree,
      statusIdentity: GitChangesStatusIdentity("one")))
    #expect(diff.repositoryID == context.id)
    #expect(diff.document.files.contains { $0.displayPath == "tracked.txt" })
    let captured = try await bundle.capturedDiff.acquire(GitCapturedDiffRequest(
      repoRoot: context.id.root, repositoryID: context.id, requestID: GitRequestID("history"),
      documentID: "history", generation: 1,
      source: .commit(objectID: try #require(snapshot.recentHistory.first?.objectID))))
    #expect(captured.repositoryID == context.id)
    #expect(captured.document.files.first?.displayPath == "tracked.txt")

    try fixture.write(".git/MERGE_HEAD", Data(String(repeating: "a", count: 40).utf8))
    let continuation = try await bundle.remoteSyncAuthority.observePullContinuation(
      repoRoot: context.id.root, requestID: GitRequestID("markers"))
    #expect(continuation.mergeInProgress)
    try FileManager.default.removeItem(at: fixture.url.appendingPathComponent(".git/MERGE_HEAD"))

    let stash = await bundle.stash.create(GitStashCreateRequest(
      repoRoot: context.id.root, target: .validatedUnstaged, operationID: GitOperationID("stash")))
    #expect(stash == .commandStarted(.succeeded, refreshDomains: [.branch, .status, .stash]))
    #expect(try Data(contentsOf: fixture.url.appendingPathComponent("tracked.txt")) == Data("initial\n".utf8))
    let requests = await transport.requests
    #expect(requests.allSatisfy { $0.root == context.id.root && $0.repository == context.binding.token })
    let applies = await transport.inputsForApply
    #expect(applies.count == 2)
    #expect(applies.allSatisfy { $0.0.last == "-" && !$0.1.isEmpty })
    #expect(requests.filter { $0.method == .markerStat }.count == 3)

    let object = try await bundle.capturedDiff.resolveStashObjectID(
      repoRoot: context.id.root, selector: "stash@{0}", requestID: GitRequestID("object"))
    let request = GitStashActionRequest(
      repoRoot: context.id.root, action: .drop, selector: "stash@{0}", objectID: object,
      operationID: GitOperationID("drop"))
    let prepared = try await bundle.stash.prepare(request)
    let confirmation = try #require(prepared.confirmationID)
    let dropped = await bundle.stash.perform(request, confirmationID: confirmation)
    #expect(dropped.commandStarted)
    let replay = await bundle.stash.perform(request, confirmationID: confirmation)
    #expect(!replay.mayHaveMutated)
    let stage = try await bundle.mutation.stageFile(
      repoRoot: context.id.root, file: GitChangedFile(path: "new.txt"), operationID: GitOperationID("stage"))
    #expect(stage.commandStartedDisposition == .succeeded)
    let commit = try await bundle.mutation.commit(
      repoRoot: context.id.root, message: "Remote commit", operationID: GitOperationID("commit"))
    #expect(commit.commandStartedDisposition == .succeeded)
    let branch = await bundle.mutation.createBranch(
      repoRoot: context.id.root, target: GitCreateBranchTarget(repositoryID: context.id, name: "topic"),
      operationID: GitOperationID("branch"))
    #expect(branch == .commandStarted(.succeeded, refreshDomains: [.branch, .status, .history]))
    let localBundle = try GitRepositoryServiceBundle(
      localRepositoryID: fixture.id, repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), contextGeneration: { _ in 1 })
    let local = await localBundle.refresh.refresh(repoRoot: fixture.id.root)
    #expect(local.snapshot?.repositoryID == fixture.id)
    #expect(local.snapshot?.recentHistory.first?.subject == "Remote commit")
    #expect(await store.model(for: context.id)?.currentSnapshot.repositoryID == context.id)

  }

  @Test(arguments: [false, true]) func uncertainMutationRequiresRefreshWithoutInventingStart(didStart: Bool) async throws {
    let context = try ServiceRemoteContext(root: "/remote/project")
    let fixture = try ServiceRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: fixture.url) }
    try await fixture.git(["init", "--initial-branch=main"])
    let transport = ServiceFixtureTransport(localID: fixture.id, uncertainty: didStart)
    let store = GitRepositoryStore()
    let bundle = try context.bundle(transport: transport, store: store)
    let completion = try await bundle.mutation.stageAll(
      repoRoot: context.id.root, operationID: GitOperationID("uncertain"))
    #expect(completion.outcomeUncertain)
    #expect(completion.commandStartObserved == didStart)
    #expect(completion.refreshDomains == [.status])
    guard case .failed(let error) = completion.commandStartedDisposition else {
      Issue.record("Uncertain command must carry a failure and refresh obligation")
      return
    }
    #expect(error.diagnosticCode == "git_outcome_uncertain")
    #expect(error.retrySuitability == .notRetryable)
    let requests = await transport.requests
    #expect(requests.last?.arguments == ["add", "--all"])
    #expect(requests.dropLast().allSatisfy { $0.arguments == ["diff", "--name-only", "--diff-filter=U", "-z"] })
    let result = GitRemoteSyncService.classifySimple(
      GitCommandResult(stdout: Data(), stderr: Data(), exitCode: 126, commandSummary: "remote git",
        didStart: didStart, outcomeUncertain: true), action: .pull, successCode: "unused")
    #expect(result.commandStartDisposition == (didStart ? .started : .possiblyDispatched))
    #expect(result.outcome == .unresolved)
    #expect(result.localRefreshEffect != nil)
  }

  @Test func mismatchedEndpointDoesNotDispatchEvenWithSameRoot() async throws {
    let first = try ServiceRemoteContext(root: "/shared/project")
    let other = try ServiceRemoteContext(root: first.id.root)
    let transport = ServiceFixtureTransport(localID: GitRepositoryID(root: "/unused"))
    let bundle = try first.bundle(transport: transport, store: GitRepositoryStore())
    for id in [GitRepositoryID(root: first.id.root), other.id] {
      let result = await bundle.commandRunner.run(GitCommandRequest(
        repoRoot: id.root, repositoryID: id, arguments: ["status"], timeout: 1,
        requestID: GitRequestID("wrong")))
      #expect(!result.didStart && !result.outcomeUncertain)
      await #expect(throws: GitRemoteTransportError.invalidRepository) {
        _ = try await bundle.files.stat(repositoryID: id, path: "file.txt")
      }
    }
    #expect(await transport.requests.isEmpty)
  }

  @Test func boundLocalFilesRejectAnotherRepositoryBeforeReading() async throws {
    let first = try ServiceRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: first.url) }
    let second = try ServiceRepositoryFixture()
    defer { try? FileManager.default.removeItem(at: second.url) }
    try first.write("file.txt", Data("first".utf8))
    try second.write("file.txt", Data("second".utf8))
    let store = GitRepositoryStore()
    let bundle = try GitRepositoryServiceBundle(
      localRepositoryID: first.id, repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), contextGeneration: { _ in 1 })
    #expect(try await bundle.files.stat(repositoryID: first.id, path: "file.txt").size == 5)
    #expect(try await bundle.files.read(
      repositoryID: first.id, path: "file.txt", offset: 0, maxBytes: 32) == Data("first".utf8))
    await #expect(throws: GitRemoteTransportError.invalidRepository) {
      _ = try await bundle.files.stat(repositoryID: second.id, path: "file.txt")
    }
    await #expect(throws: GitRemoteTransportError.invalidRepository) {
      _ = try await bundle.files.read(repositoryID: second.id, path: "file.txt", offset: 0, maxBytes: 32)
    }
    await #expect(throws: GitRemoteTransportError.invalidRepository) {
      _ = try await bundle.files.markerExists(
        repositoryID: second.id, marker: .mergeHead, requestID: GitRequestID("wrong-local"))
    }
    let unbound = GitLocalRepositoryFiles()
    #expect(try await unbound.stat(repositoryID: second.id, path: "file.txt").size == 6)
    #expect(try await unbound.read(
      repositoryID: second.id, path: "file.txt", offset: 0, maxBytes: 32) == Data("second".utf8))
  }

  @Test func boundRefreshCannotSupersedeAnotherRepository() async throws {
    let store = GitRepositoryStore()
    let first = GitRepositoryID(root: "/bound/first")
    let second = GitRepositoryID(root: "/bound/second")
    let pending = await store.beginRefresh(repositoryID: second, slices: [.workingTree])
    let before = await store.model(for: second)
    let bundle = try GitRepositoryServiceBundle(
      localRepositoryID: first, repositoryStore: store,
      operationQueue: GitOperationQueue(repositoryStore: store), contextGeneration: { _ in 1 })
    let rejected = await bundle.refresh.refresh(repoRoot: second.root, slices: [.workingTree])
    #expect(rejected.error?.diagnosticCode == "git_refresh_repository_mismatch")
    #expect(await store.model(for: second) == before)
    let accepted = await store.completeRefresh(
      request: pending,
      result: .success(GitRepositorySnapshot(
        repositoryID: second, displayName: "second", availability: GitRepositoryAvailability(state: .available))),
      slices: [.workingTree])
    #expect(accepted.error == nil)
    #expect(accepted.request.refreshGeneration == pending.refreshGeneration)
  }

  @Test func remoteErrorClassificationDoesNotProbeTheLocalFilesystem() throws {
    let result = GitCommandResult(stdout: Data(), stderr: Data(), exitCode: 128, commandSummary: "remote git")
    let error = GitErrorClassifier.readFailure(
      repoRoot: "/does-not-exist-locally", operationFamily: .status,
      endpoint: try ServiceRemoteContext(root: "/does-not-exist-locally").id.endpoint, result: result)
    #expect(error.code == .repoUnavailable)
  }
}

private struct ServiceRepositoryFixture {
  let url: URL
  var id: GitRepositoryID { GitRepositoryID(root: url.path) }

  init() throws {
    url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Documents/ibudo-task3-services-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

  func write(_ path: String, _ data: Data) throws {
    try data.write(to: url.appendingPathComponent(path))
  }

  func git(_ arguments: [String]) async throws {
    let result = await GitProcessCommandRunner().run(GitCommandRequest(
      repoRoot: id.root, arguments: arguments, standardInput: .closed,
      timeout: 10, requestID: GitRequestID(UUID().uuidString)))
    guard result.succeeded else { throw GitRemoteTransportError.unavailable }
  }
}

private struct ServiceRemoteContext {
  let receipt: GitRemoteExecutionReceipt
  let binding: GitRemoteRepositoryBinding
  var id: GitRepositoryID { GitRepositoryID(root: binding.root, endpoint: receipt.endpoint) }

  init(root: String) throws {
    let profile = try SSHProfileEditableDraft(displayName: "fixture", address: "fixture.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let target = TerminalContextTarget(
      locality: .remote, paneContentID: "git-test", cwdSource: .sshRemote, path: root,
      remoteConnectionGeneration: .init(), remoteCapabilitySessionID: "session",
      remoteSession: nil, remoteTool: nil, registrationGeneration: nil, localToolInstanceID: nil)
    receipt = try #require(GitRemoteExecutionReceipt(
      endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)), terminalTarget: target))
    binding = GitRemoteRepositoryBinding(root: root, token: "verified")
  }

  func bundle(transport: any GitRemoteTransporting, store: GitRepositoryStore) throws -> GitRepositoryServiceBundle {
    try GitRepositoryServiceBundle(
      repositoryID: id, receipt: receipt, binding: binding, transport: transport,
      repositoryStore: store, operationQueue: GitOperationQueue(repositoryStore: store),
      contextGeneration: { _ in 1 })
  }
}

private actor ServiceFixtureTransport: GitRemoteTransporting {
  let localID: GitRepositoryID
  let uncertainty: Bool?
  private(set) var requests: [GitRemoteRequest] = []
  private(set) var inputsForApply: [([String], Data)] = []

  init(localID: GitRepositoryID, uncertainty: Bool? = nil) {
    self.localID = localID
    self.uncertainty = uncertainty
  }

  func performGit(
    _ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data,
    onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    requests.append(request)
    if let uncertainty, request.arguments == ["add", "--all"] {
      throw GitRemoteTransportError.interrupted(didStart: uncertainty, dispatched: true)
    }
    let files = GitLocalRepositoryFiles()
    var payload: [String: Any] = ["exit_code": 0, "did_start": false, "timed_out": false,
      "cancelled": false, "stdout_truncated": false, "stderr_truncated": false]
    var stdout = Data()
    var stderr = Data()
    switch request.method {
    case .run:
      let arguments = request.arguments ?? []
      if arguments.first == "apply" { inputsForApply.append((arguments, input)) }
      let result = await GitProcessCommandRunner().run(GitCommandRequest(
        repoRoot: localID.root, arguments: arguments, environmentOverrides: request.environment ?? [:],
        standardInput: .data(input), timeout: 10, requestID: GitRequestID("fixture"),
        stdoutLimit: Int(request.stdoutLimit ?? 1_048_576)), onStart: onStart)
      stdout = result.stdout
      if arguments == ["rev-parse", "--show-toplevel"] { stdout = Data(((request.root ?? "") + "\n").utf8) }
      stderr = result.stderr
      payload["exit_code"] = result.exitCode
      payload["did_start"] = result.didStart
      payload["stdout_truncated"] = result.stdoutTruncated
    case .stat:
      let info = try await files.stat(repositoryID: localID, path: request.path ?? "")
      payload["kind"] = info.kind == .regular ? "file" : info.kind == .symlink ? "symlink" : "other"
      payload["size"] = info.size
    case .read:
      let data = try await files.read(
        repositoryID: localID, path: request.path ?? "", offset: request.offset ?? 0,
        maxBytes: request.maxBytes ?? GitRemoteLimits.chunkBytes)
      payload["data"] = data.base64EncodedString()
    case .markerStat:
      let exists = try await files.markerExists(
        repositoryID: localID, marker: try #require(request.marker), requestID: GitRequestID("marker"))
      payload["kind"] = exists ? "file" : "missing"
    case .discover, .conflictRead, .replace, .conflictStage:
      throw GitRemoteTransportError.unavailable
    }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return GitRemoteResponse(
      result: try decoder.decode(GitRemoteResult.self, from: JSONSerialization.data(withJSONObject: payload)),
      stdout: stdout, stderr: stderr)
  }
}
