import Foundation
import IbudoCore
import IbudoServices
import Testing

extension GitRepositoryRefreshServiceSwiftPMTests {
  @Test
  func orphanedRemoteRefDoesNotDisableBranchAndWorkingTreeRefresh() async throws {
    let repo = try Task2TemporaryRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    try task2Git(["init", "-b", "main"], at: repo)
    try task2Git(["config", "user.name", "Test"], at: repo)
    try task2Git(["config", "user.email", "test@example.com"], at: repo)
    try Data("initial".utf8).write(to: repo.appendingPathComponent("tracked.txt"))
    try task2Git(["add", "tracked.txt"], at: repo)
    try task2Git(["commit", "-m", "initial"], at: repo)
    try task2Git(["remote", "add", "origin", "https://example.invalid/origin.git"], at: repo)
    try task2Git(["remote", "add", "upstream", "https://example.invalid/upstream.git"], at: repo)
    try task2Git(["update-ref", "refs/remotes/origin/main", "HEAD"], at: repo)
    try task2Git(["update-ref", "refs/remotes/upstream/main", "HEAD"], at: repo)
    // Editing remote configuration leaves valid refs owned by no configured remote.
    try task2Git(["config", "--remove-section", "remote.upstream"], at: repo)
    try Data("edited".utf8).write(to: repo.appendingPathComponent("tracked.txt"))
    let service = GitRepositoryRefreshService(repositoryStore: GitRepositoryStore())

    let outcome = await service.refresh(repoRoot: repo.path, slices: [.branch, .workingTree])

    #expect(outcome.error == nil)
    #expect(outcome.snapshot?.branch.currentName == "main")
    #expect(outcome.snapshot?.branches.map(\.fullRefName) == ["refs/heads/main", "refs/remotes/origin/main"])
    #expect(outcome.snapshot?.workingTree.changedFiles.count == 1)
    // Refresh must not delete the user's orphaned ref to recover availability.
    #expect(try task2GitOutput(["rev-parse", "refs/remotes/upstream/main"], at: repo)
      == task2GitOutput(["rev-parse", "HEAD"], at: repo))
  }

  @Test
  func branchRefreshRejectsSwitchBetweenFinalRefAndObjectReads() async {
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(
      repositoryStore: store,
      commandRunner: FinalObservationSwitchingBranchRefreshRunner())

    let outcome = await service.refresh(repoRoot: "/repo", slices: [.branch])

    #expect(outcome.error != nil)
    #expect(await store.model(for: "/repo")?.branchRefresh.hasSuccessfulValue == false)
  }

  @Test(arguments: [false, true])
  func branchRefreshRejectsMidReadIdentityMix(headObjectChanges: Bool) async {
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(
      repositoryStore: store,
      commandRunner: SwitchingBranchRefreshRunner(headObjectChanges: headObjectChanges))

    let outcome = await service.refresh(repoRoot: "/repo", slices: [.branch])

    #expect(outcome.error != nil)
    #expect(await store.model(for: "/repo")?.branchRefresh.hasSuccessfulValue == false)
  }

  @Test
  func branchRefreshRejectsAheadBehindWithExtraToken() async {
    let service = GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore(),
      commandRunner: SwitchingBranchRefreshRunner(
        headObjectChanges: false, switchesBranch: false, aheadBehind: "1 junk 2\n"))

    let outcome = await service.refresh(repoRoot: "/repo", slices: [.branch])

    #expect(outcome.error?.code == .parseFailed)
  }

  @Test
  func branchOnlyRefreshOwnsIdentityRemotesAndPreservesWorkingTree() async throws {
    let repo = try Task2TemporaryRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    let runner = GitProcessCommandRunner()
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store, commandRunner: runner)
    try task2Git(["init", "-b", "main"], at: repo)
    try task2Git(["config", "user.name", "Test"], at: repo)
    try task2Git(["config", "user.email", "test@example.com"], at: repo)
    try Data("dirty".utf8).write(to: repo.appendingPathComponent("dirty.txt"))
    _ = await service.refresh(repoRoot: repo.path, slices: [.workingTree])
    let workingTree = try #require(await store.model(for: repo.path)?.currentSnapshot.workingTree)
    try task2Git(["add", "dirty.txt"], at: repo)
    try task2Git(["commit", "-m", "initial"], at: repo)
    try task2Git(
      ["remote", "add", "team/origin", "https://user:secret@example.invalid/repo.git"], at: repo)

    let outcome = await service.refresh(repoRoot: repo.path, slices: [.branch])

    #expect(outcome.error == nil)
    #expect(outcome.snapshot?.branch.currentName == "main")
    #expect(outcome.snapshot?.branch.isDetached == false)
    #expect(outcome.snapshot?.configuredRemoteNames.map(\.rawValue) == ["team/origin"])
    #expect(outcome.snapshot?.workingTree == workingTree)
    #expect(String(describing: outcome.snapshot).contains("secret") == false)
    #expect(String(describing: outcome.snapshot).contains("example.invalid") == false)
  }

  @Test
  func configuredUpstreamWithoutTrackingRefKeepsBranchSliceAvailable() async throws {
    let repo = try Task2TemporaryRepository()
    defer { try? FileManager.default.removeItem(at: repo) }
    try task2Git(["init", "-b", "main"], at: repo)
    try task2Git(["config", "user.name", "Test"], at: repo)
    try task2Git(["config", "user.email", "test@example.com"], at: repo)
    try Data("one".utf8).write(to: repo.appendingPathComponent("tracked.txt"))
    try task2Git(["add", "tracked.txt"], at: repo)
    try task2Git(["commit", "-m", "one"], at: repo)
    try task2Git(["remote", "add", "team/origin", "https://example.invalid/repo.git"], at: repo)
    try task2Git(
      ["config", "remote.team/origin.fetch", "+refs/heads/*:refs/cache/truth/*"], at: repo)
    try task2Git(["config", "branch.main.remote", "team/origin"], at: repo)
    try task2Git(["config", "branch.main.merge", "refs/heads/release/custom"], at: repo)

    let outcome = await GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore()
    ).refresh(repoRoot: repo.path, slices: [.branch])

    #expect(outcome.error == nil)
    #expect(outcome.snapshot?.branch.currentName == "main")
    #expect(outcome.snapshot?.configuredRemoteNames.map(\.rawValue) == ["team/origin"])
    #expect(outcome.snapshot?.branch.upstreamRemoteName?.rawValue == "team/origin")
    #expect(outcome.snapshot?.branch.upstreamRemoteFullRef?.rawValue == "refs/heads/release/custom")
    #expect(
      outcome.snapshot?.branch.upstreamTrackingFullRef?.rawValue
        == "refs/cache/truth/release/custom")
    #expect(outcome.snapshot?.branch.upstreamTrackingObjectID == nil)
  }

  @Test
  func branchRefreshUpdatesAheadBehindAndDetachedIdentity() async throws {
    let repo = try Task2TemporaryRepository()
    let remote = try Task2TemporaryRepository()
    defer {
      try? FileManager.default.removeItem(at: repo)
      try? FileManager.default.removeItem(at: remote)
    }
    try task2Git(["init", "--bare"], at: remote)
    try task2Git(["init", "-b", "main"], at: repo)
    try task2Git(["config", "user.name", "Test"], at: repo)
    try task2Git(["config", "user.email", "test@example.com"], at: repo)
    try Data("one".utf8).write(to: repo.appendingPathComponent("tracked.txt"))
    try task2Git(["add", "tracked.txt"], at: repo)
    try task2Git(["commit", "-m", "one"], at: repo)
    try task2Git(["remote", "add", "origin", remote.path], at: repo)
    try task2Git(["push", "-u", "origin", "main"], at: repo)
    try Data("two".utf8).write(to: repo.appendingPathComponent("tracked.txt"))
    try task2Git(["commit", "-am", "two"], at: repo)
    let store = GitRepositoryStore()
    let service = GitRepositoryRefreshService(repositoryStore: store)

    let attached = await service.refresh(repoRoot: repo.path, slices: [.branch])
    #expect(attached.snapshot?.branch.currentName == "main")
    #expect(attached.snapshot?.branch.aheadCount == 1)
    #expect(attached.snapshot?.branch.behindCount == 0)
    let head = try task2GitOutput(["rev-parse", "HEAD"], at: repo)
    try task2Git(["checkout", "--detach", "HEAD"], at: repo)
    let detached = await service.refresh(repoRoot: repo.path, slices: [.branch])

    #expect(detached.snapshot?.branch.currentName == nil)
    #expect(detached.snapshot?.branch.isDetached == true)
    #expect(detached.snapshot?.branch.detachedHeadOID == head)
    #expect(detached.snapshot?.branch.aheadCount == 0)
    #expect(detached.snapshot?.branch.behindCount == 0)
  }
}

private actor FinalObservationSwitchingBranchRefreshRunner: GitCommandRunning {
  private static let oid = "1111111111111111111111111111111111111111"
  private var symbolicReads = 0

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    switch request.arguments.first {
    case "remote":
      return .succeeded(stdout: Data("origin\n".utf8), stderr: Data())
    case "for-each-ref":
      let fields = [
        "refs/heads/main", Self.oid, "refs/remotes/origin/main", "*", "", "",
      ]
      return .succeeded(
        stdout: Data((fields.joined(separator: "\0") + "\0\n").utf8), stderr: Data())
    case "symbolic-ref":
      symbolicReads += 1
      let branch = symbolicReads > 2 ? "topic" : "main"
      return .succeeded(stdout: Data("\(branch)\n".utf8), stderr: Data())
    case "rev-parse":
      return .succeeded(stdout: Data("\(Self.oid)\n".utf8), stderr: Data())
    case "rev-list":
      return .succeeded(stdout: Data("1 2\n".utf8), stderr: Data())
    default:
      return .failed(exitCode: 2, stdout: Data(), stderr: Data())
    }
  }
}

actor BranchRefreshFixtureGitCommandRunner: GitCommandRunning {
  private let branchOutput: Data

  init(branchOutput: Data) {
    self.branchOutput = branchOutput
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    switch request.arguments.first {
    case "log":
      let fields = [request.arguments[5], "", "Test", "test@example.com", "2026-10-20T10:00:00+00:00", "Initial commit", ""]
      return .succeeded(stdout: Data((fields.joined(separator: "\0") + "\0").utf8), stderr: Data())
    case "remote":
      return .succeeded(stdout: Data(), stderr: Data())
    case "symbolic-ref":
      return .succeeded(stdout: Data("main\n".utf8), stderr: Data())
    case "rev-parse":
      return .succeeded(
        stdout: Data("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n".utf8), stderr: Data())
    case "for-each-ref":
      if request.arguments.last == "refs/heads/main" {
        let fields = [
          "refs/heads/main", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "", "", "",
        ]
        return .succeeded(
          stdout: Data((fields.joined(separator: "\0") + "\0\n").utf8), stderr: Data())
      }
      return .succeeded(stdout: branchOutput, stderr: Data())
    default:
      return .failed(exitCode: 2, stdout: Data(), stderr: Data())
    }
  }
}

private actor SwitchingBranchRefreshRunner: GitCommandRunning {
  private static let firstOID = "1111111111111111111111111111111111111111"
  private static let secondOID = "2222222222222222222222222222222222222222"

  let headObjectChanges: Bool
  let switchesBranch: Bool
  let aheadBehind: String
  private var symbolicReads = 0
  private var headReads = 0

  init(
    headObjectChanges: Bool,
    switchesBranch: Bool = true,
    aheadBehind: String = "1 2\n"
  ) {
    self.headObjectChanges = headObjectChanges
    self.switchesBranch = switchesBranch
    self.aheadBehind = aheadBehind
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    switch request.arguments.first {
    case "log":
      let fields = [request.arguments[5], "", "Test", "test@example.com", "2026-10-20T10:00:00+00:00", "Initial commit", ""]
      return .succeeded(stdout: Data((fields.joined(separator: "\0") + "\0").utf8), stderr: Data())
    case "remote":
      return .succeeded(stdout: Data("origin\n".utf8), stderr: Data())
    case "for-each-ref":
      let fields = [
        "refs/heads/main", Self.firstOID, "refs/remotes/origin/main", "*", "", "",
      ]
      return .succeeded(
        stdout: Data((fields.joined(separator: "\0") + "\0\n").utf8), stderr: Data())
    case "symbolic-ref":
      symbolicReads += 1
      let switched = switchesBranch && symbolicReads > 1
      return .succeeded(stdout: Data("\(switched ? "topic" : "main")\n".utf8), stderr: Data())
    case "rev-parse":
      headReads += 1
      let oid = headReads > 1 && headObjectChanges ? Self.secondOID : Self.firstOID
      return .succeeded(stdout: Data("\(oid)\n".utf8), stderr: Data())
    case "rev-list":
      return .succeeded(stdout: Data(aheadBehind.utf8), stderr: Data())
    default:
      return .failed(exitCode: 2, stdout: Data(), stderr: Data())
    }
  }
}

private func Task2TemporaryRepository() throws -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

private func task2Git(_ arguments: [String], at root: URL) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["git", "-C", root.path] + arguments
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { throw Task2GitFailure() }
}

private func task2GitOutput(_ arguments: [String], at root: URL) throws -> String {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
  process.arguments = ["git", "-C", root.path] + arguments
  let output = Pipe()
  process.standardOutput = output
  process.standardError = FileHandle.nullDevice
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { throw Task2GitFailure() }
  return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    .trimmingCharacters(in: .whitespacesAndNewlines)
}

private struct Task2GitFailure: Error {}
