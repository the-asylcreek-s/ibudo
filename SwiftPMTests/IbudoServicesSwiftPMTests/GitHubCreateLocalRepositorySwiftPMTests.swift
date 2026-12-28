import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubCreateLocalRepositorySwiftPMTests")
struct GitHubCreateLocalRepositorySwiftPMTests {
  @Test func observesExactAttachedRefHeadUpstreamAndAheadCount() async throws {
    let repository = try DisposableCreateRepository()
    defer { repository.remove() }
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")
    let observer = GitHubCreateLocalRepositoryObserver(
      remoteRepository: { name in name == "team" ? head : nil })

    let value = try await observer.observe(
      GitHubCreateLocalCapture(
        repositoryID: GitRepositoryID(root: repository.root.path), contextGeneration: 9,
        baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
        headFullRef: "refs/heads/topic", existingPullRequest: false))

    #expect(value.localRepositoryID == GitRepositoryID(root: repository.root.path))
    #expect(value.localFullRef == "refs/heads/topic")
    #expect(value.localHeadObjectID.rawValue == repository.head())
    #expect(value.upstream?.remoteName == "team")
    #expect(value.upstream?.remoteTrackingFullRef == "refs/remotes/team/topic")
    #expect(value.upstream?.ahead == 1)
    #expect(value.upstream?.behind == 0)
  }

  @Test func exactFullRefPushUpdatesBareRemoteAndObservedUpstreamTruth() async throws {
    let repository = try DisposableCreateRepository()
    defer { repository.remove() }
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")
    let runner = GitProcessCommandRunner()

    let result = await runner.run(
      GitCommandRequest(
        repoRoot: repository.root.path,
        arguments: ["push", "team", "refs/heads/topic:refs/heads/topic"],
        timeout: 10, requestID: GitRequestID("create-exact-push")))

    #expect(result.succeeded)
    #expect(repository.remoteHead() == repository.head())
    let observer = GitHubCreateLocalRepositoryObserver(
      remoteRepository: { name in name == "team" ? head : nil })
    let value = try await observer.observe(
      GitHubCreateLocalCapture(
        repositoryID: GitRepositoryID(root: repository.root.path), contextGeneration: 10,
        baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
        headFullRef: "refs/heads/topic", existingPullRequest: false))
    #expect(value.upstream?.objectID == value.localHeadObjectID)
    #expect(value.upstream?.ahead == 0)
    #expect(value.upstream?.behind == 0)
  }

  @Test func observerNeverInfersOriginWithoutExplicitSelection() async throws {
    let repository = try DisposableCreateRepository()
    defer { repository.remove() }
    try repository.removeUpstreamAndAddOrigin()
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")
    let observer = GitHubCreateLocalRepositoryObserver(
      remoteRepository: { name in ["team", "origin"].contains(name) ? head : nil })

    let value = try await observer.observe(
      GitHubCreateLocalCapture(
        repositoryID: GitRepositoryID(root: repository.root.path), contextGeneration: 11,
        baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
        headFullRef: "refs/heads/topic", existingPullRequest: false,
        selectedRemoteName: nil))

    #expect(value.upstream == nil)
    #expect(value.selectedRemote == nil)
    #expect(
      GitHubCreatePolicy.authorize(
        value,
        liveHead: try GitHubCreateHeadObservation(
          repositoryID: head, fullRef: "refs/heads/topic", objectID: nil,
          ownerKind: .user, ownerLogin: "alice")) == .unavailable(.remoteSelectionRequired))
  }

  @Test func observesSelectedRemoteTrackingRefWithoutCheckingItOut() async throws {
    let repository = try DisposableCreateRepository()
    defer { repository.remove() }
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")
    let observer = GitHubCreateLocalRepositoryObserver(
      remoteRepository: { name in name == "team" ? head : nil })

    let value = try await observer.observe(
      GitHubCreateLocalCapture(
        repositoryID: GitRepositoryID(root: repository.root.path), contextGeneration: 12,
        baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
        headFullRef: "refs/heads/topic", existingPullRequest: false,
        selectedRemoteName: "team", sourceFullRef: "refs/remotes/team/topic",
        sourceKind: .remoteTracking))

    #expect(value.localFullRef == "refs/remotes/team/topic")
    #expect(value.localHeadObjectID.rawValue == repository.remoteHead())
    #expect(value.upstream == nil)
    #expect(value.selectedRemote?.remoteTrackingFullRef == "refs/remotes/team/topic")
    #expect(value.selectedRemote?.objectID == value.localHeadObjectID)
  }

  @Test func createWritesNoTitleBodyOrTemporaryFilesInLocalRepository() async throws {
    let repository = try DisposableCreateRepository()
    defer { repository.remove() }
    try await repository.pushHead()
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")
    let observer = GitHubCreateLocalRepositoryObserver(
      remoteRepository: { name in name == "team" ? head : nil })
    let capture = GitHubCreateLocalCapture(
      repositoryID: GitRepositoryID(root: repository.root.path), contextGeneration: 12,
      baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
      headFullRef: "refs/heads/topic", existingPullRequest: false)
    let input = try await observer.observe(capture)
    let live = try GitHubCreateHeadObservation(
      repositoryID: head, fullRef: "refs/heads/topic", objectID: input.localHeadObjectID,
      ownerKind: .user, ownerLogin: "alice")
    let consequences = LocalConsequenceSequence([false, false, true])
    let runner = RecordingGitHubRunner([.success()])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCreateService(
      executor: runner, gitRunner: GitProcessCommandRunner(),
      operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { try await observer.observe(capture) }, observeHead: { _, _ in live },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(service.authorize(input, liveHead: live).authorization)
    let title = "ibudo-private-title-\(UUID().uuidString)"
    let body = "ibudo-private-body-\(UUID().uuidString)"
    let filesBefore = repository.localFiles()

    let result = await service.submit(
      authorization, title: title, body: Data(body.utf8), draft: false,
      operationID: "privacy-create")

    #expect(result.outcome == .applied)
    #expect(repository.localFiles() == filesBefore)
    #expect(repository.localFilesContain(title) == false)
    #expect(repository.localFilesContain(body) == false)
    let payload = try #require(
      JSONSerialization.jsonObject(with: await runner.requests.first!.body!) as? [String: Any])
    #expect(payload["body"] as? String == body)
  }

  @Test func nothingIsPushedToAnAddressThatIsNotTheHeadRepository() async throws {
    let repository = try DisposableCreateRepository()
    defer { repository.remove() }
    let pushedBefore = repository.remoteHead()
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "alice/repo")
    let observer = GitHubCreateLocalRepositoryObserver(
      remoteRepository: { name in name == "team" ? head : nil })
    let capture = GitHubCreateLocalCapture(
      repositoryID: GitRepositoryID(root: repository.root.path), contextGeneration: 13,
      baseRepositoryID: base, baseRefName: "main", headRepositoryID: head,
      headFullRef: "refs/heads/topic", existingPullRequest: false)
    let input = try await observer.observe(capture)
    let live = try GitHubCreateHeadObservation(
      repositoryID: head, fullRef: "refs/heads/topic", objectID: GitObjectID(pushedBefore),
      ownerKind: .user, ownerLogin: "alice")
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCreateService(
      executor: RecordingGitHubRunner([]), gitRunner: GitProcessCommandRunner(),
      operationQueue: GitOperationQueue(), operationCoordinator: coordinator,
      observeLocal: { try await observer.observe(capture) }, observeHead: { _, _ in live },
      readConsequence: { _ in false }, refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(service.authorize(input, liveHead: live).authorization)
    #expect(authorization.publishPlan.requiresPush)

    let result = await service.submit(
      authorization, title: "Title", body: Data(), draft: false, operationID: "push-elsewhere")

    #expect(result.failure == .pushFailed)
    #expect(repository.remoteHead() == pushedBefore)
  }
}

private struct DisposableCreateRepository {
  let root: URL
  let bare: URL

  init() throws {
    let parent = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-create-\(UUID().uuidString)", isDirectory: true)
    root = parent.appendingPathComponent("work", isDirectory: true)
    bare = parent.appendingPathComponent("remote.git", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try git(at: parent, ["init", "--bare", bare.path])
    try git(at: root, ["init", "--initial-branch=topic"])
    try git(at: root, ["config", "user.email", "tests@example.com"])
    try git(at: root, ["config", "user.name", "Tests"])
    try git(at: root, ["commit", "--allow-empty", "-m", "initial"])
    try git(at: root, ["remote", "add", "team", bare.path])
    try git(at: root, ["push", "--set-upstream", "team", "topic"])
    try git(at: root, ["commit", "--allow-empty", "-m", "ahead"])
  }

  func head() -> String { (try? gitOutput(at: root, ["rev-parse", "HEAD"])) ?? "" }
  func remoteHead() -> String {
    (try? gitOutput(at: bare, ["rev-parse", "refs/heads/topic"])) ?? ""
  }
  func pushHead() async throws {
    let result = await GitProcessCommandRunner().run(
      GitCommandRequest(
        repoRoot: root.path, arguments: ["push", "team", "refs/heads/topic:refs/heads/topic"],
        timeout: 10, requestID: GitRequestID("fixture-push")))
    guard result.succeeded else { throw CreateRepositoryError.gitFailed }
  }
  func removeUpstreamAndAddOrigin() throws {
    try git(at: root, ["branch", "--unset-upstream"])
    try git(at: root, ["remote", "add", "origin", bare.path])
  }
  func localFiles() -> Set<String> {
    guard let enumerator = FileManager.default.enumerator(atPath: root.path) else { return [] }
    return Set(enumerator.compactMap { $0 as? String })
  }
  func localFilesContain(_ value: String) -> Bool {
    localFiles().contains { path in
      guard let data = try? Data(contentsOf: root.appendingPathComponent(path)) else {
        return false
      }
      return data.range(of: Data(value.utf8)) != nil
    }
  }
  func remove() { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }

  private func git(at directory: URL, _ arguments: [String]) throws {
    _ = try gitOutput(at: directory, arguments)
  }

  private func gitOutput(at directory: URL, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = arguments
    process.currentDirectoryURL = directory
    let output = Pipe()
    process.standardOutput = output
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CreateRepositoryError.gitFailed }
    return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

private enum CreateRepositoryError: Error { case gitFailed }

private actor LocalConsequenceSequence {
  private var values: [Bool]
  init(_ values: [Bool]) { self.values = values }
  func next() throws -> Bool { values.removeFirst() }
}
