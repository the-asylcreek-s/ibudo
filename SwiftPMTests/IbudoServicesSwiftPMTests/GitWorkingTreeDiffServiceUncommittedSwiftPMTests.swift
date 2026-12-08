import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitWorkingTreeDiffService uncommitted scope")
struct GitWorkingTreeDiffServiceUncommittedSwiftPMTests {
  @Test
  func stagingAndUnstagingAHunkMovesItBetweenLanesOfTheSameRow() async throws {
    let repo = try UncommittedRepository()
    defer { repo.remove() }
    let original = try repo.read("sample.txt")
    try repo.write(
      "sample.txt",
      original
        .replacingOccurrences(of: "line 2\n", with: "line 2 edited\n")
        .replacingOccurrences(of: "line 40\n", with: "line 40 edited\n"))

    let before = try await repo.acquire()
    #expect(before.document.files.map(\.lane) == [.unstaged])
    #expect(before.document.files.first?.hunks?.count == 2)
    #expect(before.document.fileRail?.rows.map(\.stagedState) == [.unstaged])

    let unstaged = try #require(before.document.files.first)
    try await repo.apply(unstaged, hunk: try #require(unstaged.hunks?.first))

    let partial = try await repo.acquire()
    #expect(partial.document.files.map(\.lane) == [.staged, .unstaged])
    let staged = try #require(partial.document.files.first)
    #expect(staged.hunks?.count == 1)
    #expect(staged.hunks?.first?.lines.contains { $0.content == "line 2 edited" } == true)
    #expect(
      partial.document.files.last?.hunks?.first?.lines.contains { $0.content == "line 40 edited" }
        == true)
    #expect(partial.document.fileRail?.rows.map(\.path.value) == ["sample.txt"])
    #expect(partial.document.fileRail?.rows.map(\.stagedState) == [.partial])
    #expect(partial.document.fileRail?.rows.first?.additions == 2)
    #expect(partial.document.fileRail?.rows.first?.deletions == 2)

    try await repo.apply(staged, hunk: try #require(staged.hunks?.first))

    let after = try await repo.acquire()
    #expect(after.document.files.map(\.lane) == [.unstaged])
    #expect(after.document.files.first?.hunks?.count == 2)
    #expect(after.document.fileRail?.rows.map(\.path.value) == ["sample.txt"])
    #expect(after.document.fileRail?.rows.map(\.stagedState) == [.unstaged])
  }

  @Test
  func ignoredFileDoesNotKeepStageAllOrRevertAvailableOnceEverythingIsStaged() async throws {
    let repo = try UncommittedRepository()
    defer { repo.remove() }
    try repo.write(".gitignore", "build.log\n")
    try repo.git(["add", ".gitignore"])
    try repo.git(["commit", "-qm", "ignore"])
    try repo.write("build.log", "noise\n")
    try repo.write("sample.txt", try repo.read("sample.txt") + "staged\n")
    try repo.git(["add", "sample.txt"])

    let workingTree = try repo.status(ignored: true)

    let ignored = try #require(workingTree.changedFiles.first { $0.path == "build.log" })
    #expect(ignored.status == .ignored)
    #expect(!ignored.hasUnstagedChanges)
    #expect(!ignored.isInUncommittedScope)
    // The pane's Stage all / Unstage all toggle and Revert unstaged changes… both read this.
    #expect(!workingTree.hasUnstagedChanges)
    #expect(workingTree.hasStagedChanges)
    #expect(workingTree.changedFiles.filter(\.hasUnstagedChanges).isEmpty)
  }

  @Test
  func untrackedFileIsOneUnstagedRow() async throws {
    let repo = try UncommittedRepository()
    defer { repo.remove() }
    try repo.write("new.txt", "one\ntwo\n")

    let snapshot = try await repo.acquire()

    #expect(snapshot.document.files.map(\.lane) == [.unstaged])
    #expect(snapshot.document.files.first?.status == .added)
    #expect(snapshot.document.fileRail?.rows.map(\.stagedState) == [.unstaged])
    #expect(snapshot.document.fileRail?.rows.first?.additions == 2)
  }

  @Test
  func conflictedFileIsOneFileAndOneRow() async throws {
    let repo = try UncommittedRepository()
    defer { repo.remove() }
    let original = try repo.read("sample.txt")
    try repo.git(["checkout", "-q", "-b", "other"])
    try repo.write("sample.txt", original.replacingOccurrences(of: "line 5\n", with: "theirs\n"))
    try repo.git(["commit", "-qam", "theirs"])
    try repo.git(["checkout", "-q", "-"])
    try repo.write("sample.txt", original.replacingOccurrences(of: "line 5\n", with: "ours\n"))
    try repo.git(["commit", "-qam", "ours"])
    #expect(throws: (any Error).self) { try repo.git(["merge", "-q", "other"]) }

    let snapshot = try await repo.acquire()

    #expect(snapshot.document.files.map(\.displayPath) == ["sample.txt"])
    #expect(snapshot.document.files.map(\.lane) == [.unstaged])
    #expect(snapshot.document.fileRail?.rows.count == 1)
    #expect(snapshot.document.fileRail?.rows.first?.isConflicted == true)
  }

  @Test
  func stagedRenameWithUnstagedEditKeepsBothLanesUnderTheNewPath() async throws {
    let repo = try UncommittedRepository()
    defer { repo.remove() }
    try repo.git(["mv", "sample.txt", "renamed.txt"])
    let content = try repo.read("renamed.txt")
    try repo.write("renamed.txt", content + "appended\n")

    let snapshot = try await repo.acquire()

    #expect(snapshot.document.files.map(\.lane) == [.staged, .unstaged])
    #expect(snapshot.document.files.map(\.displayPath) == ["renamed.txt", "renamed.txt"])
    #expect(snapshot.document.files.first?.status == .renamed)
    #expect(snapshot.document.files.first?.oldDisplayPath == "sample.txt")
    #expect(Set(snapshot.document.files.map(\.fileID)).count == 2)
    #expect(snapshot.document.fileRail?.rows.map(\.path.value) == ["renamed.txt"])
    #expect(snapshot.document.fileRail?.rows.first?.stagedState == .partial)
  }

  @Test
  func untrackedFileOverThePreviewCapIsNotReadPastItsHead() async throws {
    let repo = try UncommittedRepository()
    defer { repo.remove() }
    try repo.write("big.txt", String(repeating: "x\n", count: 1_572_864))
    let files = UntrackedReadRecorder()

    let snapshot = try await repo.acquire(files: files)

    let big = try #require(snapshot.document.files.first { $0.displayPath == "big.txt" })
    #expect(big.fallback == .metadataOnly(reason: "sidebar_preview_limit"))
    #expect(await files.bytesRead(of: "big.txt") <= GitRemoteLimits.chunkBytes)
  }

  @Test
  func untrackedFilesKeepStatusOrderWhenTheFirstLoadFinishesLast() async throws {
    let repo = try UncommittedRepository()
    defer { repo.remove() }
    let names = (0..<6).map { "new-\($0).txt" }
    for name in names { try repo.write(name, "\(name)\n") }
    let files = UntrackedReadRecorder(holdFirstStatUntilOthersStarted: names[0])

    let snapshot = try await repo.acquire(files: files)

    #expect(snapshot.document.files.map(\.displayPath) == names)
  }
}

private actor UntrackedReadRecorder: GitRepositoryFiles {
  private let local = GitLocalRepositoryFiles()
  private let heldPath: String?
  private var bytes: [String: Int] = [:]
  private var statted: Set<String> = []

  init(holdFirstStatUntilOthersStarted heldPath: String? = nil) { self.heldPath = heldPath }

  func bytesRead(of path: String) -> Int { bytes[path, default: 0] }

  func stat(repositoryID: GitRepositoryID, path: String) async throws -> GitRepositoryFileInfo {
    statted.insert(path)
    if path == heldPath {
      // Finishes after at least two other loads have started, so only concurrent loads keep order by index.
      for _ in 0..<1_000 where statted.count < 3 { try await Task.sleep(for: .milliseconds(2)) }
    }
    return try await local.stat(repositoryID: repositoryID, path: path)
  }

  func read(repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int) async throws -> Data {
    let data = try await local.read(repositoryID: repositoryID, path: path, offset: offset, maxBytes: maxBytes)
    bytes[path, default: 0] += data.count
    return data
  }

  func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker, requestID: GitRequestID
  ) async throws -> Bool {
    try await local.markerExists(repositoryID: repositoryID, marker: marker, requestID: requestID)
  }
}

private struct UncommittedRepository {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-uncommitted-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try git(["init", "-q"])
    try git(["config", "user.name", "Ibudo Test"])
    try git(["config", "user.email", "test@example.invalid"])
    try write("sample.txt", (1...60).map { "line \($0)\n" }.joined())
    try git(["add", "--all"])
    try git(["commit", "-qm", "fixture"])
  }

  func remove() { try? FileManager.default.removeItem(at: root) }

  func write(_ path: String, _ body: String) throws {
    try Data(body.utf8).write(to: root.appendingPathComponent(path))
  }

  func read(_ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }

  func status(ignored: Bool = false) throws -> GitWorkingTreeSnapshot {
    let status = try git(
      ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"]
        + (ignored ? ["--ignored=matching"] : []))
    return try GitStatusParser.parseStatus(Data(status.utf8), repoRoot: root.path).get().workingTree
  }

  func acquire(files: (any GitRepositoryFiles)? = nil) async throws -> GitWorkingTreeDiffSnapshot {
    let workingTree = try status()
    let loader = files.map { GitUntrackedDiffLoader(files: $0) } ?? GitUntrackedDiffLoader()
    return try await GitWorkingTreeDiffService(
      untrackedLoader: loader, renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 512))
      .acquire(
        GitWorkingTreeDiffRequest(
          repoRoot: root.path, paneContentID: PaneContentID("pane"),
          requestID: GitRequestID("request"), documentID: "document", generation: 1,
          workingTree: workingTree, statusIdentity: GitWorkingTreeStatusIdentity(UUID().uuidString)))
  }

  func apply(_ file: DiffFile, hunk: DiffHunk) async throws {
    let operationID = GitOperationID(UUID().uuidString)
    let completion = try await GitRepositoryMutationService(operationQueue: GitOperationQueue())
      .applyHunk(
        repoRoot: root.path, file: file, hunk: hunk, operationID: operationID,
        requestID: GitRequestID(operationID.rawValue))
    #expect(completion.commandStartedDisposition == .succeeded)
  }

  @discardableResult
  func git(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = ["-C", root.path] + arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
    return String(decoding: data, as: UTF8.self)
  }
}
