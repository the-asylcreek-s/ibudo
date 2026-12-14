import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitBranchDiffSwiftPMTests", .serialized)
struct GitBranchDiffSwiftPMTests {
  private let service = GitCapturedDiffService()

  /// main: initial → main.txt. feature (checked out): initial → feature.txt, plus an unstaged edit
  /// and an untracked file.
  private func featureRepository() throws -> RefreshTemporaryGitRepository {
    let repo = try RefreshTemporaryGitRepository()
    try repo.git(["checkout", "-b", "feature"])
    try repo.write("feature.txt", "feature\n")
    try repo.git(["add", "feature.txt"])
    try repo.git(["commit", "-m", "feature"])
    try repo.git(["checkout", "main"])
    try repo.write("main.txt", "main\n")
    try repo.git(["add", "main.txt"])
    try repo.git(["commit", "-m", "main"])
    try repo.git(["checkout", "feature"])
    try repo.write("tracked.txt", "edited\n")
    try repo.write("untracked.txt", "new\n")
    return repo
  }

  @Test
  func checkoutBaseDiffsFromTheMergeBaseIncludingUncommittedWork() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }

    for refs in [GitBranchScopeRefs(), GitBranchScopeRefs(base: "refs/heads/feature")] {
      let snapshot = try await service.acquire(request(repo, .branch(refs, direct: false)))
      #expect(paths(snapshot) == ["feature.txt", "tracked.txt", "untracked.txt"])
      #expect(snapshot.branch == GitBranchDiffResolution(
        against: "main", outcome: .compared, includesWorkingTree: true, currentBranch: "refs/heads/feature"))
    }
  }

  @Test
  func otherBaseDiffsCommitsOnly() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }
    try repo.git(["checkout", "-b", "other"])

    let snapshot = try await service.acquire(
      request(repo, .branch(GitBranchScopeRefs(base: "refs/heads/feature", against: "refs/heads/main"), direct: false)))
    #expect(paths(snapshot) == ["feature.txt"])
    #expect(snapshot.branch?.includesWorkingTree == false)
  }

  @Test
  func unrelatedHistoryReportsNoMergeBaseAndDirectComparesSnapshots() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }
    try repo.git(["checkout", "--orphan", "unrelated"])
    try repo.git(["rm", "-rf", "--cached", "."])
    try repo.write("orphan.txt", "orphan\n")
    try repo.git(["add", "orphan.txt"])
    try repo.git(["commit", "-m", "orphan"])
    try repo.git(["checkout", "-f", "feature"])
    let refs = GitBranchScopeRefs(against: "refs/heads/unrelated")

    let merged = try await service.acquire(request(repo, .branch(refs, direct: false)))
    #expect(merged.branch?.outcome == .noCommonHistory)
    #expect(merged.document.files.isEmpty)

    let direct = try await service.acquire(request(repo, .branch(refs, direct: true)))
    #expect(direct.branch?.outcome == .compared)
    #expect(direct.branch?.includesWorkingTree == false)
    #expect(paths(direct).contains("feature.txt"))
    #expect(paths(direct).contains("orphan.txt"))
    #expect(!paths(direct).contains("untracked.txt"))
  }

  @Test
  func automaticWithoutADefaultBranchHasNothingToCompare() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["branch", "-m", "main", "feature"])

    let snapshot = try await service.acquire(request(repo, .branch(GitBranchScopeRefs(), direct: false)))
    #expect(snapshot.branch?.outcome == .noAgainstRef)
    #expect(snapshot.document.files.isEmpty)
  }

  @Test
  func refsMustBeFullRefNames() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    for against in ["main", "--output=/tmp/x", "refs/heads/a..b"] {
      await #expect(throws: GitCapturedDiffError.objectUnavailable) {
        try await service.acquire(request(repo, .branch(GitBranchScopeRefs(against: against), direct: false)))
      }
    }
  }

  @Test
  func perPathContextReadReturnsTheWholeCheckoutFileWithUncommittedEdits() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    let base = (1...30).map { "line \($0)" }
    try repo.write("code.swift", base.joined(separator: "\n") + "\n")
    try repo.git(["add", "code.swift"])
    try repo.git(["commit", "-m", "code"])
    try repo.git(["checkout", "-b", "feature"])
    var edited = base
    edited[4] = "committed"
    try repo.write("code.swift", edited.joined(separator: "\n") + "\n")
    try repo.git(["commit", "-am", "feature"])
    edited[24] = "uncommitted"
    try repo.write("code.swift", edited.joined(separator: "\n") + "\n")
    try repo.write("other.txt", "other\n")
    let source = GitCapturedDiffSource.branch(GitBranchScopeRefs(against: "refs/heads/main"), direct: false)
    let visible = try #require(try await service.acquire(request(repo, source))
      .document.files.first { $0.displayPath == "code.swift" })

    let snapshot = try await service.acquire(request(repo, source, path: "code.swift", contextLines: 10_000))

    #expect(paths(snapshot) == ["code.swift"])
    #expect(snapshot.branch?.includesWorkingTree == true)
    let syntax = try DiffSyntaxSource(visible: visible, expanded: try snapshot.contextFile(for: visible))
    #expect(syntax.oldText == base.joined(separator: "\n"))
    #expect(syntax.newText == edited.joined(separator: "\n"))
  }

  @Test
  func perPathContextReadOfAnUntrackedPathReturnsTheUntrackedFile() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }
    let source = GitCapturedDiffSource.branch(GitBranchScopeRefs(), direct: false)

    let snapshot = try await service.acquire(request(repo, source, path: "untracked.txt", contextLines: 10_000))

    #expect(paths(snapshot) == ["untracked.txt"])
    let lines = snapshot.document.files.first?.hunks?.flatMap(\.lines) ?? []
    #expect(lines.map(\.content) == ["new"])
    #expect(lines.allSatisfy { $0.kind == .addition })
  }

  @Test
  func largeUntrackedFileFallsBackAfterReadingOnlyItsHead() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }
    try repo.write("dump.sql", String(repeating: "insert into t values (1);\n", count: 120_000))
    let files = CountingRepositoryFiles()
    let snapshot = try await GitCapturedDiffService(files: files)
      .acquire(request(repo, .branch(GitBranchScopeRefs(), direct: false)))

    let dump = try #require(snapshot.document.files.first { $0.displayPath == "dump.sql" })
    #expect(dump.fallback != nil)
    #expect(await files.reads(of: "dump.sql") <= 1, "A file over the preview bound must not be read in full")
  }

  @Test
  func branchPatchOverTheBoundListsTrackedFilesAndKeepsUntrackedLoaded() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", String(repeating: "edited\n", count: 200))
    let service = GitCapturedDiffService(patchLimit: 512)

    let snapshot = try await service.acquire(request(repo, .branch(GitBranchScopeRefs(), direct: false)))
    let files = Dictionary(uniqueKeysWithValues: snapshot.document.files.map { ($0.displayPath, $0) })
    #expect(paths(snapshot) == ["feature.txt", "tracked.txt", "untracked.txt"])
    #expect(files["feature.txt"]?.loadState == .unloaded)
    #expect(files["tracked.txt"]?.loadState == .unloaded)
    #expect(files["tracked.txt"]?.stats.additions == 200)
    #expect(files["untracked.txt"]?.loadState == nil)
    #expect(files["untracked.txt"]?.hunks?.isEmpty == false)

    let feature = try #require(files["feature.txt"])
    let loaded = try await service.acquire(request(repo, .branch(GitBranchScopeRefs(), direct: false),
      path: "feature.txt")).contextFile(for: feature)
    #expect(loaded.fileID == feature.fileID && loaded.hunks?.isEmpty == false)
  }

  @Test
  func untrackedFilesKeepListingOrderWhenTheFirstLoadFinishesLast() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }
    let names = (0..<6).map { "new-\($0).txt" }
    for name in names { try repo.write(name, "\(name)\n") }
    let files = StallingRepositoryFiles(stalledPath: "new-0.txt", releaseAfterStats: 3)

    let snapshot = try await GitCapturedDiffService(files: files)
      .acquire(request(repo, .branch(GitBranchScopeRefs(), direct: false)))

    let untracked = snapshot.document.files.map(\.displayPath).filter { $0.hasPrefix("new-") }
    #expect(untracked == names)
  }

  @Test
  func cancellingWhileUntrackedFilesLoadThrowsCancelled() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }
    let files = StallingRepositoryFiles(stalledPath: "untracked.txt", releaseAfterStats: .max)
    let service = GitCapturedDiffService(files: files)
    let request = request(repo, .branch(GitBranchScopeRefs(), direct: false))

    let task = Task { try await service.acquire(request) }
    while !(await files.isStalled) { try await Task.sleep(for: .milliseconds(2)) }
    task.cancel()

    await #expect(throws: GitCapturedDiffError.cancelled) { try await task.value }
  }

  @Test
  func transportFailureWhileUntrackedFilesLoadThrowsCommandFailure() async throws {
    let repo = try featureRepository()
    defer { try? repo.remove() }
    let files = TransportFailingRepositoryFiles(
      error: GitRemoteTransportError.interrupted(didStart: false, dispatched: true))
    let service = GitCapturedDiffService(files: files)
    let request = request(repo, .branch(GitBranchScopeRefs(), direct: false))

    await #expect(throws: GitCapturedDiffError.commandFailure) {
      try await service.acquire(request)
    }
  }

  private func request(
    _ repo: RefreshTemporaryGitRepository, _ source: GitCapturedDiffSource, path: String? = nil,
    contextLines: Int? = nil
  ) -> GitCapturedDiffRequest {
    GitCapturedDiffRequest(
      repoRoot: repo.canonicalRoot, requestID: GitRequestID(UUID().uuidString),
      documentID: "branch", generation: 1, source: source,
      path: path.flatMap(RepositoryRelativePath.init(rawValue:)), contextLines: contextLines)
  }

  private func paths(_ snapshot: GitCapturedDiffSnapshot) -> [String] {
    snapshot.document.files.map(\.displayPath).sorted()
  }
}

/// Holds one path's `stat` until `releaseAfterStats` distinct paths have been statted (or the task is cancelled).
private actor StallingRepositoryFiles: GitRepositoryFiles {
  private let local = GitLocalRepositoryFiles()
  private let stalledPath: String
  private let releaseAfterStats: Int
  private var statted: Set<String> = []
  private(set) var isStalled = false

  init(stalledPath: String, releaseAfterStats: Int) {
    self.stalledPath = stalledPath
    self.releaseAfterStats = releaseAfterStats
  }

  func stat(repositoryID: GitRepositoryID, path: String) async throws -> GitRepositoryFileInfo {
    statted.insert(path)
    if path == stalledPath {
      isStalled = true
      // Bounded so a sequential loader (which never starts the other stats) still finishes.
      for _ in 0..<500 where statted.count < releaseAfterStats { try await Task.sleep(for: .milliseconds(2)) }
    }
    return try await local.stat(repositoryID: repositoryID, path: path)
  }

  func read(repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int) async throws -> Data {
    try await local.read(repositoryID: repositoryID, path: path, offset: offset, maxBytes: maxBytes)
  }

  func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker, requestID: GitRequestID
  ) async throws -> Bool {
    try await local.markerExists(repositoryID: repositoryID, marker: marker, requestID: requestID)
  }
}

private actor CountingRepositoryFiles: GitRepositoryFiles {
  private let local = GitLocalRepositoryFiles()
  private var readCounts: [String: Int] = [:]

  func reads(of path: String) -> Int { readCounts[path, default: 0] }

  func stat(repositoryID: GitRepositoryID, path: String) async throws -> GitRepositoryFileInfo {
    try await local.stat(repositoryID: repositoryID, path: path)
  }

  func read(repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int) async throws -> Data {
    readCounts[path, default: 0] += 1
    return try await local.read(repositoryID: repositoryID, path: path, offset: offset, maxBytes: maxBytes)
  }

  func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker, requestID: GitRequestID
  ) async throws -> Bool {
    try await local.markerExists(repositoryID: repositoryID, marker: marker, requestID: requestID)
  }
}

private struct TransportFailingRepositoryFiles: GitRepositoryFiles {
  let error: GitRemoteTransportError

  func stat(repositoryID: GitRepositoryID, path: String) async throws -> GitRepositoryFileInfo {
    throw error
  }

  func read(repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int) async throws -> Data {
    throw error
  }

  func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker, requestID: GitRequestID
  ) async throws -> Bool {
    throw error
  }
}
