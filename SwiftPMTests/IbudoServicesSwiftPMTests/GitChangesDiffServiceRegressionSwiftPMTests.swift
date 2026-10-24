import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitChangesDiffServiceRegressionSwiftPMTests", .serialized)
struct GitChangesDiffServiceRegressionSwiftPMTests {
  @Test
  func stagedCopyUsesUnchangedSourceMetadata() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    try repo.write("source.txt", Data("copy source\n".utf8))
    try repo.git(["add", "source.txt"])
    try repo.git(["commit", "-m", "Add copy source"])
    try repo.write("copied.txt", Data("copy source\n".utf8))
    try repo.git(["add", "copied.txt"])
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "copied.txt", oldPath: "source.txt", status: .copied,
        stagedState: .copied, bucket: .staged)
    ])

    let snapshot = try await service.acquire(request(repo: repo, mode: .staged, status: status))

    let copied = try #require(snapshot.document.files.first)
    #expect(copied.status == .copied)
    #expect(copied.oldDisplayPath == "source.txt")
    #expect(copied.displayPath == "copied.txt")
  }

  @Test
  func cleanRepositoryExcludesIgnoredStatusRecords() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    try repo.write(".gitignore", Data("ignored.log\n".utf8))
    try repo.git(["add", ".gitignore"])
    try repo.git(["commit", "-m", "Ignore logs"])
    try repo.write("ignored.log", Data("ignored\n".utf8))
    let statusOutcome = await GitRepositoryRefreshService(
      repositoryStore: GitRepositoryStore()
    ).refresh(repoRoot: repo.root.path, slices: [.workingTree])
    let workingTree = try #require(statusOutcome.snapshot?.workingTree)
    #expect(workingTree.changedFiles.contains { $0.status == .ignored })

    let snapshot = try await service.acquire(
      request(repo: repo, mode: .workingTree, status: workingTree))

    #expect(snapshot.document.files.isEmpty)
    #expect(snapshot.document.fileRail?.rows.isEmpty == true)
    #expect(snapshot.fileActionsByID.isEmpty)
  }

  @Test
  func binarySpacePathRemainsOneFile() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    try repo.write("a b.bin", Data([0, 1, 2]))
    try repo.git(["add", "a b.bin"])
    try repo.git(["commit", "-m", "Add binary"])
    try repo.write("a b.bin", Data([0, 3, 4]))
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "a b.bin", status: .modified, unstagedState: .modified)
    ])

    let snapshot = try await service.acquire(
      request(repo: repo, mode: .workingTree, status: status))

    #expect(snapshot.document.files.count == 1)
    #expect(snapshot.document.files.first?.displayPath == "a b.bin")
    #expect(snapshot.document.files.first?.isBinary == true)
    #expect(snapshot.document.fileRail?.rows.map(\.path.value) == ["a b.bin"])
  }

  @Test
  func trackedTextSpacePathRemainsOneStructuredFile() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    try repo.write("name with space.txt", Data("old\n".utf8))
    try repo.git(["add", "name with space.txt"])
    try repo.git(["commit", "-m", "Add spaced path"])
    try repo.write("name with space.txt", Data("new\n".utf8))
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(
        path: "name with space.txt", status: .modified, unstagedState: .modified)
    ])

    let snapshot = try await service.acquire(
      request(repo: repo, mode: .workingTree, status: status))

    let file = try #require(snapshot.document.files.first)
    #expect(snapshot.document.files.count == 1)
    #expect(file.displayPath == "name with space.txt")
    #expect(file.oldDisplayPath == nil)
    #expect(file.hunks?.count == 1)
    #expect(file.hunks?.first?.header == "@@ -1 +1 @@")
    #expect(snapshot.document.fileRail?.rows.map(\.path.value) == ["name with space.txt"])
  }

  @Test
  func modeOnlyPathContainingInternalDestinationPrefixHasNoGhostFile() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    try repo.write("dir b/foo", Data("mode only\n".utf8))
    try repo.git(["add", "dir b/foo"])
    try repo.git(["commit", "-m", "Add mode-only file"])
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: repo.root.appendingPathComponent("dir b/foo").path)
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "dir b/foo", status: .modified, unstagedState: .modified)
    ])

    let snapshot = try await service.acquire(
      request(repo: repo, mode: .workingTree, status: status))

    #expect(snapshot.document.files.map(\.displayPath) == ["dir b/foo"])
    #expect(snapshot.document.fileRail?.rows.map(\.path.value) == ["dir b/foo"])
  }

  @Test
  func binaryPathContainingInternalDestinationPrefixHasNoGhostFile() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    try repo.write("foo b/image.bin", Data([0, 1, 2]))
    try repo.git(["add", "foo b/image.bin"])
    try repo.git(["commit", "-m", "Add binary with internal prefix"])
    try repo.write("foo b/image.bin", Data([0, 3, 4]))
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "foo b/image.bin", status: .modified, unstagedState: .modified)
    ])

    let snapshot = try await service.acquire(
      request(repo: repo, mode: .workingTree, status: status))

    #expect(snapshot.document.files.map(\.displayPath) == ["foo b/image.bin"])
    #expect(snapshot.document.fileRail?.rows.map(\.path.value) == ["foo b/image.bin"])
  }

  @Test
  func fileAndLineIdentitySurviveRefreshAndNeighborReordering() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    let path = "dir/café notes.txt"
    try repo.write(path, Data("old\n".utf8))
    try repo.write("neighbor.txt", Data("before\n".utf8))
    try repo.git(["add", "."])
    try repo.git(["commit", "-m", "Add sources"])
    try repo.write(path, Data("new\n".utf8))
    try repo.write("neighbor.txt", Data("after\n".utf8))
    let file = GitChangedFile(path: path, status: .modified, unstagedState: .modified)
    let neighbor = GitChangedFile(
      path: "neighbor.txt", status: .modified, unstagedState: .modified)
    let first = request(
      repo: repo, mode: .workingTree, status: .init(changedFiles: [file, neighbor]))
    let refreshed = request(
      repo: repo, mode: .workingTree, status: .init(changedFiles: [neighbor, file]),
      generation: 2)
    let firstMetadata = try await service.acquireMetadata(first)
    let refreshedMetadata = try await service.acquireMetadata(refreshed)
    let firstFile = try await service.acquireFile(
      first, path: #require(RepositoryRelativePath(rawValue: path)))
    let refreshedFile = try await service.acquireFile(
      refreshed, path: #require(RepositoryRelativePath(rawValue: path)))

    #expect(firstMetadata.document.files[0].fileID == refreshedMetadata.document.files[1].fileID)
    #expect(firstFile.fileID == firstMetadata.document.files[0].fileID)
    #expect(firstFile.fileID == refreshedFile.fileID)
    #expect(firstFile.hunks == refreshedFile.hunks)
    #expect(firstMetadata.document.files[0].fileID != firstMetadata.document.files[1].fileID)

    let selected = try #require(firstFile.hunks?.first?.lines.first { $0.kind == .addition })
    let anchor = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: firstFile.fileID, lineID: selected.lineID, side: .new, offset: 0),
      end: DiffLineAnchor(fileID: firstFile.fileID, lineID: selected.lineID, side: .new,
        offset: selected.content.utf16.count))
    let refreshedDocument = try await service.acquire(refreshed).document
    #expect(firstFile.hunks == refreshedDocument.files.first { $0.fileID == firstFile.fileID }?.hunks)
    #expect(ComposerDiffSelection.resolve(anchor, in: refreshedDocument, repoRoot: repo.root.path) != nil)

    try repo.write(path, Data("changed again\n".utf8))
    let changed = try await service.acquireFile(
      refreshed, path: #require(RepositoryRelativePath(rawValue: path)))
    let changedDocument = try await service.acquire(refreshed).document
    #expect(ComposerDiffSelection.resolve(anchor, in: changedDocument, repoRoot: repo.root.path) == nil)
    #expect(changed.fileID == firstFile.fileID)
    #expect(changed.hunks?.first?.hunkID != firstFile.hunks?.first?.hunkID)
    #expect(changed.hunks?.first?.lines.first?.lineID != firstFile.hunks?.first?.lines.first?.lineID)
  }

  @Test
  func untrackedIdentitySurvivesRefreshAndStagedLaneRemainsDistinct() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    try repo.write("notes.txt", Data("original\n".utf8))
    try repo.git(["add", "."])
    try repo.git(["commit", "-m", "Add source"])
    try repo.write("notes.txt", Data("staged\n".utf8))
    try repo.git(["add", "."])
    try repo.write("notes.txt", Data("working\n".utf8))
    try repo.write("new:é.txt", Data("untracked\n".utf8))
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "notes.txt", status: .modified,
        stagedState: .modified, unstagedState: .modified),
      GitChangedFile(path: "new:é.txt", status: .untracked, unstagedState: .untracked),
    ])
    let initial = try await service.acquire(request(repo: repo, mode: .workingTree, status: status))
    let refreshed = try await service.acquire(
      request(repo: repo, mode: .workingTree, status: status, generation: 2))
    #expect(initial.document.files == refreshed.document.files)
    let staged = try await service.acquire(request(repo: repo, mode: .staged, status: status))
    #expect(staged.document.files.first?.fileID != initial.document.files.first?.fileID)
  }

  @Test
  func renamedFileUsesDestinationIdentityAndRetainsOriginalPath() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    try repo.write("old.txt", Data("one\ntwo\nthree\nfour\nfive\n".utf8))
    try repo.git(["add", "."])
    try repo.git(["commit", "-m", "Add rename source"])
    try repo.git(["mv", "old.txt", "renamed.txt"])
    try repo.write("renamed.txt", Data("one\ntwo\nthree\nfour\nchanged\n".utf8))
    try repo.git(["add", "."])
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "renamed.txt", oldPath: "old.txt", status: .renamed,
        stagedState: .renamed, bucket: .staged)
    ])
    let first = request(repo: repo, mode: .staged, status: status)
    let refreshed = request(repo: repo, mode: .staged, status: status, generation: 2)
    let metadata = try await service.acquireMetadata(first)
    let loaded = try await service.acquireFile(
      refreshed, path: #require(RepositoryRelativePath(rawValue: "renamed.txt")))
    let original = try await service.acquire(first).document.files.first
    #expect(loaded.fileID == metadata.document.files.first?.fileID)
    #expect(loaded.oldDisplayPath == "old.txt")
    #expect(loaded.hunks == original?.hunks)
  }

  @Test
  func sidebarSeparatesStagedAndUnstagedChangesAndLiteralPaths() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    let path = "file[1].txt"
    try repo.write(path, Data("original\n".utf8))
    try repo.write("file1.txt", Data("neighbor\n".utf8))
    try repo.git(["add", "."])
    try repo.git(["commit", "-m", "Add fixtures"])
    try repo.write(path, Data("staged\n".utf8))
    try repo.git(["add", "."])
    try repo.write(path, Data("staged\nworking\n".utf8))
    try repo.write("file1.txt", Data("other\n".utf8))
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: path, status: .modified,
        stagedState: .modified, unstagedState: .modified, bucket: .partiallyStaged)
    ])
    let acquisition = request(repo: repo, mode: .workingTree, status: status)
    let file = try await service.acquireSidebarFile(
      acquisition, path: #require(RepositoryRelativePath(rawValue: path)))
    let stats = try await service.acquireSidebarStatistics(acquisition)
    #expect(file.displayPath == path)
    #expect(file.lane == .unstaged)
    #expect(file.stats == DiffStats(additions: 1, deletions: 0))
    #expect(stats[path] == file.stats)
    #expect(file.hunks?.flatMap(\.lines).map(\.content) == ["staged", "working"])
    let stagedRequest = request(repo: repo, mode: .staged, status: status)
    let staged = try await service.acquireSidebarFile(stagedRequest,
      path: #require(RepositoryRelativePath(rawValue: path)))
    #expect(staged.lane == .staged)
    #expect(staged.hunks?.flatMap(\.lines).map(\.content) == ["original", "staged"])
    #expect(staged.stats == DiffStats(additions: 1, deletions: 1))
    #expect(try await service.acquireSidebarStatistics(stagedRequest)[path] == staged.stats)

    try repo.write(path, Data("original\n".utf8))
    let cancelled = try await service.acquireSidebarFile(
      acquisition, path: #require(RepositoryRelativePath(rawValue: path)))
    #expect(cancelled.hunks?.flatMap(\.lines).map(\.content) == ["staged", "original"])
  }

  @Test
  func sidebarSupportsUnbornRepositoriesAndBoundsUntrackedPreviews() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    try repo.write("staged.txt", Data("staged\n".utf8))
    try repo.git(["add", "."])
    try repo.write("staged.txt", Data("staged\nworking\n".utf8))
    try repo.write("new.txt", Data("new\n".utf8))
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: "staged.txt", status: .added,
        stagedState: .added, unstagedState: .modified, bucket: .partiallyStaged),
      GitChangedFile(path: "new.txt", status: .untracked,
        unstagedState: .untracked, bucket: .untracked),
    ])
    let acquisition = request(repo: repo, mode: .workingTree, status: status)
    let file = try await service.acquireSidebarFile(
      acquisition, path: #require(RepositoryRelativePath(rawValue: "staged.txt")))
    let stats = try await service.acquireSidebarStatistics(acquisition)
    #expect(file.stats == DiffStats(additions: 1, deletions: 0))
    let stagedRequest = request(repo: repo, mode: .staged, status: status)
    let staged = try await service.acquireSidebarFile(stagedRequest,
      path: #require(RepositoryRelativePath(rawValue: "staged.txt")))
    #expect(staged.stats == DiffStats(additions: 1, deletions: 0))
    #expect(try await service.acquireSidebarStatistics(stagedRequest)["new.txt"] == nil)
    #expect(stats["staged.txt"] == file.stats)
    #expect(stats["new.txt"] == DiffStats(additions: 1, deletions: 0))
    try repo.write("new.txt", Data(repeating: 65, count: 2 * 1_024 * 1_024 + 1))
    let large = try await service.acquireSidebarFile(
      acquisition, path: #require(RepositoryRelativePath(rawValue: "new.txt")))
    let largeStats = try await service.acquireSidebarStatistics(acquisition)
    #expect(largeStats["new.txt"] == nil)
    #expect(large.hunks == nil)
    #expect(large.fallback == .metadataOnly(reason: "sidebar_preview_limit"))
  }

  @Test
  func sidebarRowsHaveDistinctIdentityAcrossFilesAndContentUpdates() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    try repo.write("one.txt", Data("first\n".utf8))
    try repo.write("two.txt", Data("second\n".utf8))
    let status = GitWorkingTreeSnapshot(changedFiles: ["one.txt", "two.txt"].map {
      GitChangedFile(path: $0, status: .untracked, unstagedState: .untracked, bucket: .untracked)
    })
    let acquisition = request(repo: repo, mode: .workingTree, status: status)
    let first = try await service.acquireSidebarFile(
      acquisition, path: #require(RepositoryRelativePath(rawValue: "one.txt")))
    let second = try await service.acquireSidebarFile(
      acquisition, path: #require(RepositoryRelativePath(rawValue: "two.txt")))
    #expect(first.hunks?.first?.hunkID != second.hunks?.first?.hunkID)
    #expect(first.hunks?.first?.lines.first?.lineID != second.hunks?.first?.lines.first?.lineID)
    try repo.write("one.txt", Data("updated\n".utf8))
    let updated = try await service.acquireSidebarFile(
      acquisition, path: #require(RepositoryRelativePath(rawValue: "one.txt")))
    #expect(first.fileID == updated.fileID)
    #expect(first.hunks?.first?.hunkID != updated.hunks?.first?.hunkID)
    #expect(updated.hunks?.first?.lines.first?.content == "updated")
  }

  @Test
  func sidebarSeparatesStagedDeletionFromUntrackedReplacement() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    let path = "recreated [1].txt"
    try repo.write(path, Data("original\n".utf8))
    try repo.git(["add", "."])
    try repo.git(["commit", "-m", "Add fixture"])
    try repo.git(["rm", "--cached", "--", path])
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: path, status: .untracked,
        stagedState: .deleted, unstagedState: .untracked, bucket: .partiallyStaged)
    ])
    let acquisition = request(repo: repo, mode: .workingTree, status: status)
    let unchanged = try await service.acquireSidebarFile(
      acquisition, path: #require(RepositoryRelativePath(rawValue: path)))
    #expect(unchanged.stats == DiffStats(additions: 1, deletions: 0))
    #expect(try await service.acquireSidebarStatistics(acquisition)[path] == unchanged.stats)
    let stagedRequest = request(repo: repo, mode: .staged, status: status)
    let deletion = try await service.acquireSidebarFile(stagedRequest,
      path: #require(RepositoryRelativePath(rawValue: path)))
    #expect(deletion.stats == DiffStats(additions: 0, deletions: 1))
    #expect(deletion.hunks?.flatMap(\.lines).map(\.kind) == [.deletion])
    #expect(try await service.acquireSidebarStatistics(stagedRequest)[path] == deletion.stats)
    try repo.write(path, Data("replacement\n".utf8))
    let changed = try await service.acquireSidebarFile(
      acquisition, path: #require(RepositoryRelativePath(rawValue: path)))
    #expect(changed.stats == DiffStats(additions: 1, deletions: 0))
    #expect(changed.hunks?.flatMap(\.lines).map(\.content) == ["replacement"])
    #expect(try await service.acquireSidebarStatistics(acquisition)[path] == changed.stats)
  }

  @Test
  func sidebarLineLimitIncludesEmptyLinesAndPreservesBoundary() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    for staged in [false, true] {
      for count in [10_000, 10_001, 20_000] {
        try repo.write("lines.txt", Data(repeating: 10, count: count))
        if staged { try repo.git(["add", "lines.txt"]) }
        let status = GitWorkingTreeSnapshot(changedFiles: [
          GitChangedFile(path: "lines.txt", status: staged ? .added : .untracked,
            stagedState: staged ? .added : .none,
            unstagedState: staged ? .none : .untracked, bucket: staged ? .staged : .untracked)
        ])
        let file = try await service.acquireSidebarFile(
          request(repo: repo, mode: staged ? .staged : .workingTree, status: status),
          path: #require(RepositoryRelativePath(rawValue: "lines.txt")))
        if count == 10_000 {
          #expect(file.hunks?.flatMap(\.lines).count == count)
          #expect(file.hunks?.last?.lines.last?.newLineNumber == count)
        } else {
          #expect(file.hunks == nil)
          #expect(file.fallback == .metadataOnly(reason: "sidebar_preview_limit"))
        }
      }
    }
  }

  @Test
  func sidebarExpandedContextUsesTheCorrectLaneAndChangesPaneCanReloadIt() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    let path = "context[1].txt"
    var lines = (1...140).map { "line \($0)" }
    try repo.write(path, Data((lines.joined(separator: "\n") + "\n").utf8))
    try repo.git(["add", "."])
    try repo.git(["commit", "-m", "Context fixture"])
    lines[39] = "staged forty"
    try repo.write(path, Data((lines.joined(separator: "\n") + "\n").utf8))
    try repo.git(["add", "."])
    lines[99] = "working hundred"
    try repo.write(path, Data(lines.joined(separator: "\n").utf8))
    let status = GitWorkingTreeSnapshot(changedFiles: [
      GitChangedFile(path: path, status: .modified, stagedState: .modified,
        unstagedState: .modified, bucket: .partiallyStaged)
    ])
    let relative = try #require(RepositoryRelativePath(rawValue: path))
    for mode in [GitChangesDiffSourceMode.staged, .workingTree] {
      var request = request(repo: repo, mode: mode, status: status)
      let compact = try await service.acquireSidebarFile(request, path: relative)
      let expanded = try await service.acquireSidebarFile(request, path: relative, contextLines: 23)
      #expect(expanded.hunks!.flatMap(\.lines).count > compact.hunks!.flatMap(\.lines).count)
      #expect(expanded.stats == compact.stats)
      let contents = expanded.hunks!.flatMap(\.lines).map(\.content)
      #expect(contents.contains(mode == .staged ? "staged forty" : "working hundred"))
      if mode == .staged { #expect(!contents.contains("working hundred")) }
      request.contextLines = 23
      let reopened = try await service.acquireFile(request, path: relative)
      #expect(reopened.hunks!.flatMap(\.lines).map(\.content) == contents)
      #expect(reopened.lane == expanded.lane)
    }
  }

  @Test
  func changesPaneLoadsLiteralPathsInBothLanes() async throws {
    let repo = try RegressionGitRepository()
    defer { try? repo.remove() }
    let paths = ["[draft].txt", "*.txt", ":(exclude)notes.txt"]
    for path in paths { try repo.write(path, Data("original\n".utf8)) }
    try repo.git(["add", "."])
    try repo.git(["commit", "-m", "Literal path fixture"])
    for path in paths { try repo.write(path, Data("staged \(path)\n".utf8)) }
    try repo.git(["add", "."])
    for path in paths { try repo.write(path, Data("working \(path)\n".utf8)) }
    let status = GitWorkingTreeSnapshot(changedFiles: paths.map {
      GitChangedFile(path: $0, status: .modified, stagedState: .modified,
        unstagedState: .modified, bucket: .partiallyStaged)
    })
    for mode in [GitChangesDiffSourceMode.staged, .workingTree] {
      let acquisition = request(repo: repo, mode: mode, status: status)
      for path in paths {
        let relative = try #require(RepositoryRelativePath(rawValue: path))
        let native = try await service.acquireFile(acquisition, path: relative)
        let sidebar = try await service.acquireSidebarFile(acquisition, path: relative)
        let contents = try #require(native.hunks).flatMap(\.lines).map(\.content)
        #expect(contents.contains("\(mode == .staged ? "staged" : "working") \(path)"))
        #expect(contents == sidebar.hunks?.flatMap(\.lines).map(\.content))
        #expect(native.stats == sidebar.stats)
      }
    }
  }

  private var service: GitChangesDiffService {
    GitChangesDiffService(renderPolicy: Self.policy)
  }

  private func request(
    repo: RegressionGitRepository,
    mode: GitChangesDiffSourceMode,
    status: GitWorkingTreeSnapshot,
    generation: Int = 1
  ) -> GitChangesDiffRequest {
    GitChangesDiffRequest(
      repoRoot: repo.root.path, paneContentID: PaneContentID("pane"),
      requestID: GitRequestID("request"), documentID: "document", generation: generation,
      sourceMode: mode, workingTree: status,
      statusIdentity: GitChangesStatusIdentity("status"))
  }

  private static let policy = DiffRenderPolicy(boundedFallbackBytes: 512)
}

private struct RegressionGitRepository {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-changes-regression-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try git(["init", "-b", "main"])
    try git(["config", "user.name", "Ibudo Test"])
    try git(["config", "user.email", "ibudo@example.com"])
  }

  func write(_ path: String, _ data: Data) throws {
    let file = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: file)
  }

  func git(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "-C", root.path] + arguments
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw RegressionGitError.failed }
  }

  func remove() throws {
    try FileManager.default.removeItem(at: root)
  }
}

private enum RegressionGitError: Error {
  case failed
}
