import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitImagePreviewReader")
struct GitImagePreviewReaderSwiftPMTests {
  private static let head = Data([0x89, 0x50, 0x4E, 0x47, 0, 1])
  private static let index = Data([0x89, 0x50, 0x4E, 0x47, 0, 2])
  private static let worktree = Data([0x89, 0x50, 0x4E, 0x47, 0, 3])

  @Test
  func eachLaneReadsTheVersionItShows() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("image.png", Self.head)
    try repo.write("removed.png", Self.head)
    try repo.git(["add", "--all"])
    try repo.git(["commit", "-m", "Initial"])
    try repo.write("image.png", Self.index)
    try repo.git(["add", "image.png"])
    try repo.write("image.png", Self.worktree)
    try repo.git(["rm", "--quiet", "removed.png"])
    try repo.write("new.png", Self.worktree)
    let changed = [
      GitChangedFile(path: "image.png", stagedState: .modified, unstagedState: .modified),
      GitChangedFile(path: "removed.png", status: .deleted, stagedState: .deleted, unstagedState: .none),
      GitChangedFile(path: "new.png", status: .untracked, unstagedState: .untracked),
    ]

    #expect(try await repo.read("image.png", lane: .unstaged, changed: changed) == Self.worktree)
    #expect(try await repo.read("image.png", lane: .staged, changed: changed) == Self.index)
    #expect(try await repo.read("removed.png", lane: .staged, changed: changed) == Self.head)
    #expect(try await repo.read("new.png", lane: .unstaged, changed: changed) == Self.worktree)
  }

  @Test
  func unstagedDeletionReadsTheIndexVersion() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("image.png", Self.head)
    try repo.git(["add", "--all"])
    try repo.git(["commit", "-m", "Initial"])
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent("image.png"))
    let changed = [GitChangedFile(path: "image.png", status: .deleted, unstagedState: .deleted)]

    #expect(try await repo.read("image.png", lane: .unstaged, changed: changed) == Self.head)
  }

  @Test
  func stagedPathThatLooksLikeAStageReadsItsOwnBlob() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("image.png", Self.head)
    try repo.write("0:image.png", Self.index)
    try repo.git(["add", "--all"])
    let changed = [GitChangedFile(path: "0:image.png", status: .added, stagedState: .added)]

    #expect(try await repo.read("0:image.png", lane: .staged, changed: changed) == Self.index)
  }

  @Test
  func aKnownVersionIsNotReadAgain() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("image.png", Self.index)
    try repo.git(["add", "--all"])
    try repo.write("image.png", Self.worktree)
    let changed = [GitChangedFile(path: "image.png", stagedState: .added, unstagedState: .modified)]

    for lane in [DiffLaneIdentity.unstaged, .staged] {
      guard case .loaded(_, let version) = try await repo.readVersioned("image.png", lane: lane, changed: changed)
      else { Issue.record("The first read returned no image"); return }
      #expect(version != nil)
      #expect(
        try await repo.readVersioned("image.png", lane: lane, changed: changed, known: version) == .unchanged)
    }
  }

  @Test
  func anEditedImageIsReadAgain() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    let changed = [GitChangedFile(path: "image.png", status: .untracked, unstagedState: .untracked)]
    try repo.write("image.png", Self.head)
    guard case .loaded(_, let version) = try await repo.readVersioned("image.png", lane: .unstaged, changed: changed)
    else { Issue.record("The first read returned no image"); return }
    // The same size, so only the modification time tells them apart.
    try repo.write("image.png", Self.worktree)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: 5)],
      ofItemAtPath: repo.root.appendingPathComponent("image.png").path)

    guard case .loaded(let data, _) = try await repo.readVersioned(
      "image.png", lane: .unstaged, changed: changed, known: version)
    else { Issue.record("An edited image was reported unchanged"); return }
    #expect(data == Self.worktree)
  }

  @Test
  func commitsShowTheirOwnVersionAndDeletionsTheRemovedOne() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("image.png", Self.head)
    try repo.git(["add", "--all"])
    try repo.git(["commit", "-m", "Add"])
    let added = try repo.head()
    try repo.write("image.png", Self.index)
    try repo.git(["commit", "--all", "-m", "Change"])
    let changed = try repo.head()
    try repo.git(["rm", "--quiet", "image.png"])
    try repo.git(["commit", "-m", "Delete"])
    let deleted = try repo.head()

    #expect(try await repo.readCaptured(.commit(objectID: added)) == Self.head)
    #expect(try await repo.readCaptured(.commit(objectID: changed)) == Self.index)
    #expect(try await repo.readCaptured(.commit(objectID: deleted)) == Self.index)
  }

  @Test
  func stashesShowTheStashedVersion() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("image.png", Self.head)
    try repo.write("removed.png", Self.head)
    try repo.git(["add", "--all"])
    try repo.git(["commit", "-m", "Initial"])
    try repo.write("image.png", Self.index)
    try repo.write("untracked.png", Self.worktree)
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent("removed.png"))
    try repo.git(["stash", "push", "--include-untracked"])
    let stash = GitCapturedDiffSource.stash(objectID: try repo.objectID("stash@{0}"))

    #expect(try await repo.readCaptured(stash) == Self.index)
    #expect(try await repo.readCaptured(stash, path: "removed.png") == Self.head)
    #expect(try await repo.readCaptured(stash, path: "untracked.png") == Self.worktree)
  }

  @Test
  func branchesWithTheWorkingTreeShowTheFileOnDisk() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("image.png", Self.head)
    try repo.git(["add", "--all"])
    try repo.git(["commit", "-m", "Initial"])
    try repo.git(["checkout", "--quiet", "-b", "feature"])
    try repo.write("image.png", Self.index)
    try repo.git(["commit", "--all", "-m", "Change"])
    try repo.write("image.png", Self.worktree)
    try repo.write("untracked.png", Self.head)
    let refs = GitBranchScopeRefs(base: nil, against: "refs/heads/main")

    #expect(try await repo.readCaptured(.branch(refs, direct: false)) == Self.worktree)
    #expect(try await repo.readCaptured(.branch(refs, direct: false), path: "untracked.png") == Self.head)
    #expect(try await repo.readCaptured(.branch(refs, direct: true)) == Self.index)
  }

  @Test
  func oversizedImagesAreNotRead() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("new.png", Self.worktree)
    try repo.git(["add", "new.png"])
    let changed = [GitChangedFile(path: "new.png", stagedState: .added, unstagedState: .modified)]

    for lane in [DiffLaneIdentity.unstaged, .staged] {
      #expect(
        try await repo.readVersioned("new.png", lane: lane, changed: changed, byteLimit: 4) == .unavailable)
    }
  }

  @Test
  func largeUntrackedBinaryKeepsTheBinaryReason() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("large.png", Self.worktree)
    try repo.write("large.txt", Data("text over the limit\n".utf8))
    let loader = GitUntrackedDiffLoader(files: GitLocalRepositoryFiles())

    let binary = try await loader.load(
      repositoryID: repo.id, path: "large.png", generation: 1, fileIndex: 0, byteLimit: 4)
    let text = try await loader.load(
      repositoryID: repo.id, path: "large.txt", generation: 1, fileIndex: 0, byteLimit: 4)

    #expect(binary.fallback == .metadataOnly(reason: "binary"))
    #expect(binary.isBinaryImage)
    #expect(text.fallback == .metadataOnly(reason: "sidebar_preview_limit"))
  }

  @Test
  func untrackedBinaryWithManyNewlinesKeepsTheBinaryReason() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("lines.png", Self.worktree + Data([10, 10, 10]))
    let loader = GitUntrackedDiffLoader(files: GitLocalRepositoryFiles())

    let file = try await loader.load(
      repositoryID: repo.id, path: "lines.png", generation: 1, fileIndex: 0, lineLimit: 1)

    #expect(file.fallback == .metadataOnly(reason: "binary"))
  }
}

private struct ImagePreviewRepository {
  let root: URL
  var id: GitRepositoryID { GitRepositoryID(root: root.path) }

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-image-preview-\(UUID().uuidString)")
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try git(["init", "-b", "main"])
    try git(["config", "user.name", "Ibudo Test"])
    try git(["config", "user.email", "ibudo@example.com"])
  }

  func write(_ path: String, _ data: Data) throws {
    try data.write(to: root.appendingPathComponent(path))
  }

  func read(
    _ path: String, lane: DiffLaneIdentity, changed: [GitChangedFile],
    byteLimit: Int = GitImagePreviewReader.defaultByteLimit
  ) async throws -> Data? {
    guard case .loaded(let data, _) = try await readVersioned(
      path, lane: lane, changed: changed, byteLimit: byteLimit) else { return nil }
    return data
  }

  func readVersioned(
    _ path: String, lane: DiffLaneIdentity, changed: [GitChangedFile], known: GitImageVersion? = nil,
    byteLimit: Int = GitImagePreviewReader.defaultByteLimit
  ) async throws -> GitImagePreviewRead {
    let request = GitWorkingTreeDiffRequest(
      repoRoot: root.path, paneContentID: PaneContentID("pane"), requestID: GitRequestID("request"),
      documentID: "document", generation: 1,
      workingTree: GitWorkingTreeSnapshot(changedFiles: changed),
      statusIdentity: GitWorkingTreeStatusIdentity("status"))
    return try await reader(byteLimit).read(
      request, path: try #require(RepositoryRelativePath(rawValue: path)), lane: lane, known: known)
  }

  func readCaptured(_ source: GitCapturedDiffSource, path: String = "image.png") async throws -> Data? {
    let snapshot = try await GitCapturedDiffService().acquire(GitCapturedDiffRequest(
      repoRoot: root.path, requestID: GitRequestID("captured"), documentID: "document", generation: 1,
      source: source))
    let file = try #require(snapshot.document.files.first { $0.displayPath == path })
    #expect(file.isBinaryImage)
    guard case .loaded(let data, _) = try await reader().readCaptured(
      file, includesWorkingTree: snapshot.branch?.includesWorkingTree == true, repositoryID: id,
      requestID: GitRequestID("image")) else { return nil }
    return data
  }

  func head() throws -> GitObjectID { try objectID("HEAD") }

  func objectID(_ revision: String) throws -> GitObjectID {
    let pipe = Pipe()
    let process = Process()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = ["-C", root.path, "rev-parse", revision]
    process.standardOutput = pipe
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return try GitObjectID(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
  }

  private func reader(_ byteLimit: Int = GitImagePreviewReader.defaultByteLimit) -> GitImagePreviewReader {
    GitImagePreviewReader(
      commandRunner: GitProcessCommandRunner(), files: GitLocalRepositoryFiles(), byteLimit: byteLimit)
  }

  func git(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = ["-C", root.path] + arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw GitWorkingTreeDiffError.commandFailed }
  }

  func remove() {
    try? FileManager.default.removeItem(at: root)
  }
}
