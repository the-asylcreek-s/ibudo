import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("GitRepositoryWatchLayoutResolverSwiftPMTests", .serialized)
struct GitRepositoryWatchLayoutResolverSwiftPMTests {
  @Test
  func resolvesOrdinaryRepositoryIncludingMissingPackedRefsAndUnbornHead() async throws {
    let fixture = try GitWatchRepositoryFixture()
    defer { fixture.remove() }
    try fixture.git(["init", fixture.root.path])
    let repositoryID = GitRepositoryID(root: fixture.root.path)

    let layout = try await GitRepositoryWatchLayoutResolver().resolve(
      repositoryID: repositoryID,
      requestID: GitRequestID("ordinary")
    )

    #expect(layout.repositoryID == repositoryID)
    #expect(layout.worktreeRoot == repositoryID.root)
    #expect(layout.worktreeGitDirectory == repositoryID.root + "/.git")
    #expect(layout.commonGitDirectory == layout.worktreeGitDirectory)
    #expect(layout.indexPath.hasSuffix("/.git/index"))
    #expect(layout.headPath == layout.worktreeGitDirectory + "/HEAD")
    #expect(layout.refsDirectory == layout.commonGitDirectory + "/refs")
    #expect(layout.packedRefsPath.hasSuffix("/.git/packed-refs"))
    #expect(FileManager.default.fileExists(atPath: layout.packedRefsPath) == false)
  }

  @Test
  func resolvesLinkedWorktreeGitFileAndSharedRefs() async throws {
    let fixture = try GitWatchRepositoryFixture()
    defer { fixture.remove() }
    try fixture.git(["init", fixture.root.path])
    try fixture.git(["-C", fixture.root.path, "config", "user.email", "test@example.com"])
    try fixture.git(["-C", fixture.root.path, "config", "user.name", "Test"])
    try "tracked".write(
      to: fixture.root.appendingPathComponent("tracked.txt"),
      atomically: true,
      encoding: .utf8
    )
    try fixture.git(["-C", fixture.root.path, "add", "tracked.txt"])
    try fixture.git(["-C", fixture.root.path, "commit", "-m", "initial"])
    let linked = fixture.container.appendingPathComponent("linked", isDirectory: true)
    try fixture.git(["-C", fixture.root.path, "worktree", "add", linked.path, "-b", "linked"])

    let layout = try await GitRepositoryWatchLayoutResolver().resolve(
      repositoryID: GitRepositoryID(root: linked.path),
      requestID: GitRequestID("linked")
    )

    #expect(FileManager.default.fileExists(atPath: linked.appendingPathComponent(".git").path))
    #expect(layout.worktreeGitDirectory.contains("/.git/worktrees/linked"))
    #expect(layout.commonGitDirectory == fixture.root.appendingPathComponent(".git").path)
    #expect(layout.refsDirectory == fixture.root.appendingPathComponent(".git/refs").path)
    #expect(layout.indexPath.hasPrefix(layout.worktreeGitDirectory + "/"))
    #expect(layout.headPath.hasPrefix(layout.worktreeGitDirectory + "/"))
  }

  @Test
  func rejectsRepositoryIdentityMismatch() async throws {
    let fixture = try GitWatchRepositoryFixture()
    defer { fixture.remove() }
    try fixture.git(["init", fixture.root.path])
    let other = fixture.container.appendingPathComponent("other", isDirectory: true)
    try fixture.git(["init", other.path])
    let runner = MismatchingLayoutGitRunner(
      wrapped: GitProcessCommandRunner(),
      replacementRoot: other.path
    )

    await #expect(throws: GitRepositoryWatchLayoutResolverError.repositoryMismatch) {
      try await GitRepositoryWatchLayoutResolver(commandRunner: runner).resolve(
        repositoryID: GitRepositoryID(root: fixture.root.path),
        requestID: GitRequestID("mismatch")
      )
    }
  }

  @Test
  func startupValidatorRejectsLayoutWhoseAdminPathsDoNotMatchGit() async throws {
    let fixture = try GitWatchRepositoryFixture()
    defer { fixture.remove() }
    try fixture.git(["init", fixture.root.path])
    let repositoryID = GitRepositoryID(root: fixture.root.path)
    let current = try await GitRepositoryWatchLayoutResolver().resolve(
      repositoryID: repositoryID,
      requestID: GitRequestID("current-layout")
    )
    let stale = try GitRepositoryWatchLayout(
      repositoryID: repositoryID,
      worktreeRoot: current.worktreeRoot,
      worktreeGitDirectory: current.worktreeGitDirectory,
      commonGitDirectory: current.commonGitDirectory,
      indexPath: current.indexPath + ".stale",
      headPath: current.headPath,
      refsDirectory: current.refsDirectory,
      packedRefsPath: current.packedRefsPath,
      stashRefPath: current.stashRefPath
    )

    await #expect(throws: GitRepositoryWatchLayoutResolverError.repositoryMismatch) {
      try await GitResolvedRepositoryWatchLayoutValidator().validate(
        stale,
        requestID: GitRequestID("stale-layout")
      )
    }
  }

  @Test
  func preservesTrailingSpaceInRepositoryPath() async throws {
    let fixture = try GitWatchRepositoryFixture(rootName: "repository ")
    defer { fixture.remove() }
    try fixture.git(["init", fixture.root.path])
    let repositoryID = GitRepositoryID(root: fixture.root.path)

    let layout = try await GitRepositoryWatchLayoutResolver().resolve(
      repositoryID: repositoryID,
      requestID: GitRequestID("trailing-space")
    )

    #expect(layout.worktreeRoot == repositoryID.root)
    #expect(layout.worktreeRoot.hasSuffix("repository "))
    #expect(layout.worktreeGitDirectory == repositoryID.root + "/.git")
  }
}

private final class MismatchingLayoutGitRunner: GitCommandRunning, @unchecked Sendable {
  private let wrapped: any GitCommandRunning
  private let replacementRoot: String

  init(wrapped: any GitCommandRunning, replacementRoot: String) {
    self.wrapped = wrapped
    self.replacementRoot = replacementRoot
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments.contains("--show-toplevel") {
      return .succeeded(stdout: Data((replacementRoot + "\n").utf8), stderr: Data())
    }
    return await wrapped.run(request)
  }
}

private struct GitWatchRepositoryFixture {
  let container: URL
  let root: URL

  init(rootName: String = "repository") throws {
    container = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-git-watch-layout-\(UUID().uuidString)", isDirectory: true)
    root = container.appendingPathComponent(rootName, isDirectory: true)
    try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
  }

  func git(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw GitWatchFixtureError.gitFailed(arguments)
    }
  }

  func remove() {
    try? FileManager.default.removeItem(at: container)
  }
}

private enum GitWatchFixtureError: Error {
  case gitFailed([String])
}
