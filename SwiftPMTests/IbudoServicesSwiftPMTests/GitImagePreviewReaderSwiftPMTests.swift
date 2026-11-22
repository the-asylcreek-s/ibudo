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

    #expect(try await repo.read("image.png", mode: .workingTree, changed: changed) == Self.worktree)
    #expect(try await repo.read("image.png", mode: .staged, changed: changed) == Self.index)
    #expect(try await repo.read("removed.png", mode: .staged, changed: changed) == Self.head)
    #expect(try await repo.read("new.png", mode: .workingTree, changed: changed) == Self.worktree)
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

    #expect(try await repo.read("image.png", mode: .workingTree, changed: changed) == Self.head)
  }

  @Test
  func stagedPathThatLooksLikeAStageReadsItsOwnBlob() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("image.png", Self.head)
    try repo.write("0:image.png", Self.index)
    try repo.git(["add", "--all"])
    let changed = [GitChangedFile(path: "0:image.png", status: .added, stagedState: .added)]

    #expect(try await repo.read("0:image.png", mode: .staged, changed: changed) == Self.index)
  }

  @Test
  func oversizedImagesAreNotRead() async throws {
    let repo = try ImagePreviewRepository()
    defer { repo.remove() }
    try repo.write("new.png", Self.worktree)
    let changed = [GitChangedFile(path: "new.png", status: .untracked, unstagedState: .untracked)]

    await #expect(throws: GitChangesDiffError.commandFailed) {
      try await repo.read("new.png", mode: .workingTree, changed: changed, byteLimit: 4)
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
    _ path: String, mode: GitChangesDiffSourceMode, changed: [GitChangedFile],
    byteLimit: Int = GitImagePreviewReader.defaultByteLimit
  ) async throws -> Data {
    let reader = GitImagePreviewReader(
      commandRunner: GitProcessCommandRunner(), files: GitLocalRepositoryFiles(), byteLimit: byteLimit)
    let request = GitChangesDiffRequest(
      repoRoot: root.path, paneContentID: PaneContentID("pane"), requestID: GitRequestID("request"),
      documentID: "document", generation: 1, sourceMode: mode,
      workingTree: GitWorkingTreeSnapshot(changedFiles: changed),
      statusIdentity: GitChangesStatusIdentity("status"))
    return try await reader.read(request, path: try #require(RepositoryRelativePath(rawValue: path)))
  }

  func git(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", root.path] + arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw GitChangesDiffError.commandFailed }
  }

  func remove() {
    try? FileManager.default.removeItem(at: root)
  }
}
