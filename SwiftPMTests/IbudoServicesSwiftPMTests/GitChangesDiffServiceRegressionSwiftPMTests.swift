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
