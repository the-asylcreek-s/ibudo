import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitCapturedDiffServiceSwiftPMTests", .serialized)
struct GitCapturedDiffServiceSwiftPMTests {
  private static let policy = DiffRenderPolicy(boundedFallbackBytes: 262_144)

  @Test
  func rootOrdinaryAndMergeCommitsUseExactFirstParentSemantics() async throws {
    let repo = try CapturedDiffTemporaryGitRepository()
    defer { try? repo.remove() }
    let service = GitCapturedDiffService(renderPolicy: Self.policy)
    let root = try repo.objectID("HEAD")

    try repo.write("tracked.txt", "ordinary\n")
    try repo.git(["commit", "-am", "ordinary"])
    let ordinary = try repo.objectID("HEAD")
    try repo.git(["checkout", "-b", "side", root.rawValue])
    try repo.write("side.txt", "side\n")
    try repo.git(["add", "side.txt"])
    try repo.git(["commit", "-m", "side"])
    try repo.git(["checkout", "main"])
    try repo.write("main.txt", "main\n")
    try repo.git(["add", "main.txt"])
    try repo.git(["commit", "-m", "main"])
    try repo.git(["merge", "--no-ff", "side", "-m", "merge"])
    let merge = try repo.objectID("HEAD")

    let rootSnapshot = try await service.acquire(repo.request(source: .commit(objectID: root)))
    let ordinarySnapshot = try await service.acquire(
      repo.request(source: .commit(objectID: ordinary)))
    let mergeSnapshot = try await service.acquire(repo.request(source: .commit(objectID: merge)))

    #expect(rootSnapshot.document.files.map(\.displayPath) == ["tracked.txt"])
    #expect(ordinarySnapshot.document.files.map(\.displayPath) == ["tracked.txt"])
    #expect(mergeSnapshot.document.files.map(\.displayPath) == ["side.txt"])
    #expect(mergeSnapshot.document.capabilities.navigation)
    #expect(mergeSnapshot.document.capabilities.copy)
    #expect(mergeSnapshot.document.capabilities.fileAction == false)
    #expect(mergeSnapshot.document.fileRail?.rows.allSatisfy {
      $0.stageActionID == nil && $0.unstageActionID == nil
    } == true)
  }

  @Test
  func perPathContextReadReturnsTheWholeFileOfACommit() async throws {
    let repo = try CapturedDiffTemporaryGitRepository()
    defer { try? repo.remove() }
    let old = (1...40).map { "line \($0)" }
    var new = old
    new[19] = "changed"
    try repo.write("code.swift", old.joined(separator: "\n") + "\n")
    try repo.git(["add", "code.swift"])
    try repo.git(["commit", "-m", "add code"])
    try repo.write("code.swift", new.joined(separator: "\n") + "\n")
    try repo.write("tracked.txt", "other\n")
    try repo.git(["commit", "-am", "edit"])
    let commit = try repo.objectID("HEAD")
    let service = GitCapturedDiffService(renderPolicy: Self.policy)
    let visible = try #require(try await service.acquire(repo.request(source: .commit(objectID: commit)))
      .document.files.first { $0.displayPath == "code.swift" })

    let snapshot = try await service.acquire(GitCapturedDiffRequest(
      repoRoot: repo.root.path, requestID: GitRequestID(UUID().uuidString), documentID: "context",
      generation: 1, source: .commit(objectID: commit),
      path: RepositoryRelativePath(rawValue: "code.swift"), contextLines: 10_000))

    #expect(snapshot.document.files.map(\.displayPath) == ["code.swift"])
    let source = try DiffSyntaxSource(visible: visible, expanded: try snapshot.contextFile(for: visible))
    #expect(source.oldText == old.joined(separator: "\n"))
    #expect(source.newText == new.joined(separator: "\n"))
  }

  @Test
  func capturedCommitDoesNotFollowHeadOrBranchMovement() async throws {
    let repo = try CapturedDiffTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("captured.txt", "captured\n")
    try repo.git(["add", "captured.txt"])
    try repo.git(["commit", "-m", "captured"])
    let captured = try repo.objectID("HEAD")
    try repo.write("later.txt", "later\n")
    try repo.git(["add", "later.txt"])
    try repo.git(["commit", "-m", "later"])
    let currentHead = try repo.objectID("HEAD")

    let snapshot = try await GitCapturedDiffService(renderPolicy: Self.policy)
      .acquire(repo.request(source: .commit(objectID: captured)))

    #expect(currentHead != captured)
    #expect(snapshot.source == .commit(objectID: captured))
    #expect(snapshot.document.files.map(\.displayPath) == ["captured.txt"])
    #expect(snapshot.document.files.contains { $0.displayPath == "later.txt" } == false)
  }

  @Test
  func stashDiffIncludesTrackedAndRecordedUntrackedContent() async throws {
    let repo = try CapturedDiffTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "stashed tracked\n")
    try repo.write("untracked.txt", "stashed untracked\n")
    try repo.git(["stash", "push", "-u", "-m", "captured"])
    let stash = try repo.objectID("stash@{0}")

    let snapshot = try await GitCapturedDiffService(renderPolicy: Self.policy)
      .acquire(repo.request(source: .stash(objectID: stash)))

    #expect(Set(snapshot.document.files.map(\.displayPath)) == ["tracked.txt", "untracked.txt"])
    #expect(snapshot.document.summary.filesChanged == 2)
  }

  @Test
  func selectorResolutionDetectsRenumberingWithoutRetargetingCapturedStash() async throws {
    let repo = try CapturedDiffTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "old stash\n")
    try repo.git(["stash", "push", "-m", "old"])
    let oldStash = try repo.objectID("stash@{0}")
    try repo.write("tracked.txt", "new stash\n")
    try repo.git(["stash", "push", "-m", "new"])
    let service = GitCapturedDiffService(renderPolicy: Self.policy)

    let currentSelector = try await service.resolveStashObjectID(
      repoRoot: repo.root.path,
      selector: "stash@{0}",
      requestID: GitRequestID("selector")
    )
    let snapshot = try await service.acquire(repo.request(source: .stash(objectID: oldStash)))

    #expect(currentSelector != oldStash)
    #expect(snapshot.source == .stash(objectID: oldStash))
    #expect(snapshot.document.files.first?.hunks?.flatMap(\.lines).contains {
      $0.kind == .addition && $0.content == "old stash"
    } == true)
  }

  @Test
  func currentStashEntryTracksExactObjectMembershipAcrossRenumberAndDrop() async throws {
    let repo = try CapturedDiffTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "old stash\n")
    try repo.git(["stash", "push", "-m", "old"])
    let oldStash = try repo.objectID("stash@{0}")
    try repo.write("tracked.txt", "new stash\n")
    try repo.git(["stash", "push", "-m", "new"])
    let service = GitCapturedDiffService(renderPolicy: Self.policy)

    let renumbered = try await service.currentStashEntry(
      repoRoot: repo.root.path,
      objectID: oldStash,
      requestID: GitRequestID("renumbered")
    )

    #expect(renumbered?.ref == "stash@{1}")
    #expect(renumbered?.objectID == oldStash)

    try repo.git(["stash", "drop", "stash@{1}"])
    try repo.git(["cat-file", "-e", "\(oldStash.rawValue)^{commit}"])

    let dropped = try await service.currentStashEntry(
      repoRoot: repo.root.path,
      objectID: oldStash,
      requestID: GitRequestID("dropped")
    )
    #expect(dropped == nil)
  }

  @Test
  func missingObjectAndInvalidSelectorAreClassifiedAsUnavailable() async throws {
    let repo = try CapturedDiffTemporaryGitRepository()
    defer { try? repo.remove() }
    let missing = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let service = GitCapturedDiffService(renderPolicy: Self.policy)

    await #expect(throws: GitCapturedDiffError.objectUnavailable) {
      try await service.acquire(repo.request(source: .commit(objectID: missing)))
    }
    await #expect(throws: GitCapturedDiffError.objectUnavailable) {
      try await service.resolveStashObjectID(
        repoRoot: repo.root.path,
        selector: "stash@{01}",
        requestID: GitRequestID("invalid-selector")
      )
    }
  }

  @Test
  func patchOverTheBoundListsFilesAndLoadsEachOnDemand() async throws {
    let repo = try CapturedDiffTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("small.txt", "one\ntwo\nthree\nfour\n")
    try repo.git(["add", "small.txt"])
    try repo.git(["commit", "-m", "small"])
    try repo.write("tracked.txt", String(repeating: "changed\n", count: 100))
    try repo.git(["mv", "small.txt", "moved.txt"])
    try repo.write("moved.txt", "one\ntwo\nthree\nfive\n")
    try repo.git(["commit", "-am", "large"])
    let commit = try repo.objectID("HEAD")
    let service = GitCapturedDiffService(patchLimit: 512, renderPolicy: Self.policy)

    let listed = try await service.acquire(repo.request(source: .commit(objectID: commit))).document
    #expect(listed.files.map(\.displayPath) == ["moved.txt", "tracked.txt"])
    #expect(listed.files.map(\.status) == [.renamed, .modified])
    #expect(listed.files.map(\.oldDisplayPath) == ["small.txt", nil])
    #expect(listed.files.map(\.stats) == [DiffStats(additions: 1, deletions: 1), DiffStats(additions: 100, deletions: 1)])
    #expect(listed.files.allSatisfy { $0.loadState == .unloaded && $0.hunks == nil })
    #expect(listed.summary.additions == 101)

    func load(_ visible: DiffFile) async throws -> DiffFile {
      try await service.acquireFile(GitCapturedDiffRequest(
        repoRoot: repo.root.path, requestID: GitRequestID(UUID().uuidString), documentID: "file", generation: 1,
        source: .commit(objectID: commit), path: RepositoryRelativePath(rawValue: visible.displayPath),
        oldPath: visible.oldDisplayPath.flatMap(RepositoryRelativePath.init(rawValue:))), visible: visible)
    }
    let moved = try await load(listed.files[0])
    #expect(moved.fileID == listed.files[0].fileID)
    #expect(moved.loadState == nil && moved.fallback == nil)
    #expect(moved.hunks?.flatMap(\.lines).map(\.content).contains("five") == true)
    let tracked = try await load(listed.files[1])
    #expect(tracked.fallback == .metadataOnly(reason: "sidebar_preview_limit"))
    #expect(tracked.loadState == nil && tracked.stats == listed.files[1].stats)
  }

  @Test
  func timeoutAndUnavailableGitRemainDistinct() async throws {
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let request = GitCapturedDiffRequest(
      repoRoot: "/repo",
      requestID: GitRequestID("classification"),
      documentID: "document",
      generation: 1,
      source: .commit(objectID: objectID)
    )
    let timeout = GitCommandResult(
      stdout: Data(),
      stderr: Data(),
      exitCode: 1,
      commandSummary: "git",
      timedOut: true
    )
    let unavailable = GitCommandResult(
      stdout: Data(),
      stderr: Data(),
      exitCode: 127,
      commandSummary: "git"
    )

    await #expect(throws: GitCapturedDiffError.timeout) {
      try await GitCapturedDiffService(
        commandRunner: CapturedDiffFixedRunner(result: timeout),
        renderPolicy: Self.policy
      ).acquire(request)
    }
    await #expect(throws: GitCapturedDiffError.gitUnavailable) {
      try await GitCapturedDiffService(
        commandRunner: CapturedDiffFixedRunner(result: unavailable),
        renderPolicy: Self.policy
      ).acquire(request)
    }
  }
}

private struct CapturedDiffFixedRunner: GitCommandRunning {
  let result: GitCommandResult

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    result
  }
}

private struct CapturedDiffTemporaryGitRepository {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-captured-diff-\(UUID().uuidString)", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try git(["init"])
      try git(["checkout", "-b", "main"])
      try git(["config", "user.name", "Ibudo Test"])
      try git(["config", "user.email", "ibudo@example.com"])
      try write("tracked.txt", "initial\n")
      try git(["add", "tracked.txt"])
      try git(["commit", "-m", "initial"])
    } catch {
      try? remove()
      throw error
    }
  }

  func request(source: GitCapturedDiffSource) -> GitCapturedDiffRequest {
    GitCapturedDiffRequest(
      repoRoot: root.path,
      requestID: GitRequestID(UUID().uuidString),
      documentID: UUID().uuidString,
      generation: 1,
      source: source
    )
  }

  func objectID(_ revision: String) throws -> GitObjectID {
    try GitObjectID(gitOutput(["rev-parse", "--verify", revision]).trimmingCharacters(
      in: .whitespacesAndNewlines))
  }

  func write(_ path: String, _ contents: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data(contents.utf8).write(to: url)
  }

  func git(_ arguments: [String]) throws {
    _ = try gitOutput(arguments)
  }

  func gitOutput(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", root.path] + arguments
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    guard process.terminationStatus == 0 else {
      let message = stderr.fileHandleForReading.readDataToEndOfFile()
      throw CapturedDiffGitTestFailure(
        String(data: message, encoding: .utf8) ?? "Git command failed.")
    }
    return String(data: output, encoding: .utf8) ?? ""
  }

  func remove() throws {
    try FileManager.default.removeItem(at: root)
  }
}

private struct CapturedDiffGitTestFailure: Error {
  let message: String

  init(_ message: String) {
    self.message = message
  }
}
