import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRepositoryDiscardServiceSwiftPMTests")
struct GitRepositoryDiscardServiceSwiftPMTests {
  @Test func unstagedPreservesIndexAndStagedRename() async throws {
    let repo = try DiscardRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("tracked.txt", "staged\n")
    try repo.git(["mv", "old.txt", "renamed.txt"])
    try repo.write("new.txt", "staged addition\n")
    try repo.git(["add", "--all"])
    let index = try repo.git(["write-tree"])
    try repo.write("tracked.txt", "unstaged\n")
    try repo.write("renamed.txt", "renamed edit\n")
    try repo.write("new.txt", "unstaged addition\n")
    try repo.write("untracked.txt", "remove me\n")
    let completion = try await repo.discard(try repo.files())
    #expect(completion.commandStartedDisposition == .succeeded)
    #expect(try repo.git(["write-tree"]) == index)
    #expect(try repo.read("tracked.txt") == "staged\n")
    #expect(try repo.read("new.txt") == "staged addition\n")
    #expect(try repo.read("renamed.txt") == "old\n")
    #expect(!repo.exists("untracked.txt"))
    #expect(!repo.exists("old.txt"))
  }

  @Test func unstagedDeletionRestoresFileWithoutTouchingOtherEdits() async throws {
    let repo = try DiscardRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent("old.txt"))
    let selected = try repo.files()
    try repo.write("tracked.txt", "keep this edit\n")
    _ = try await repo.discard(selected)
    #expect(try repo.read("old.txt") == "old\n")
    #expect(try repo.read("tracked.txt") == "keep this edit\n")
  }

  @Test func capturedLiteralSelectionLeavesOtherAndNewFilesAlone() async throws {
    let repo = try DiscardRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("file*.txt", "delete\n")
    try repo.write("file-decoy.txt", "keep\n")
    try repo.write(":(glob)literal.txt", "delete\n")
    let selected = try repo.files().filter { $0.path != "file-decoy.txt" }
    try repo.write("arrived-later.txt", "keep\n")
    _ = try await repo.discard(selected)
    #expect(!repo.exists("file*.txt"))
    #expect(!repo.exists(":(glob)literal.txt"))
    #expect(try repo.read("file-decoy.txt") == "keep\n")
    #expect(try repo.read("arrived-later.txt") == "keep\n")
  }

  @Test func changedStagingSelectionIsRejectedBeforeMutation() async throws {
    let repo = try DiscardRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("tracked.txt", "edit\n")
    let selected = try repo.files()
    try repo.git(["add", "tracked.txt"])
    let index = try repo.git(["write-tree"])
    await #expect(throws: GitContractError.self) { try await repo.discard(selected) }
    #expect(try repo.git(["write-tree"]) == index)
    #expect(try repo.read("tracked.txt") == "edit\n")
  }

  @Test func unbornRepositoryPreservesStagedAdditionAndDeletesUntracked() async throws {
    let repo = try DiscardRepository(initialCommit: false)
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try repo.write("new.txt", "staged\n")
    try repo.git(["add", "new.txt"])
    let stagedOnly = try repo.files()
    await #expect(throws: GitContractError.self) { try await repo.discard(stagedOnly) }
    try repo.write("new.txt", "unstaged\n")
    try repo.write("untracked.txt", "untracked\n")
    let completion = try await repo.discard(try repo.files())
    #expect(completion.commandStartedDisposition == .succeeded)
    #expect(try repo.read("new.txt") == "staged\n")
    #expect(!repo.exists("untracked.txt"))
  }

  @Test func refusesDirectoryObstructionsIncludingIgnoredContents() async throws {
    for ignored in [false, true] {
      let repo = try DiscardRepository()
      defer { try? FileManager.default.removeItem(at: repo.root) }
      try FileManager.default.removeItem(at: repo.root.appendingPathComponent("tracked.txt"))
      try FileManager.default.createDirectory(at: repo.root.appendingPathComponent("tracked.txt"), withIntermediateDirectories: true)
      let selected = try repo.files().filter { $0.path == "tracked.txt" }
      try repo.write("tracked.txt/valuable", "keep\n")
      if ignored { try repo.write(".git/info/exclude", "tracked.txt/\n") }
      await #expect(throws: GitContractError.self) { try await repo.discard(selected) }
      #expect(try repo.read("tracked.txt/valuable") == "keep\n")
    }
  }

  @Test func refusesSymlinkAncestorsWithoutRemovingThem() async throws {
    let repo = try DiscardRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try FileManager.default.createDirectory(at: repo.root.appendingPathComponent("dir"), withIntermediateDirectories: true)
    try repo.write("dir/file", "original\n")
    try repo.git(["add", "--all"])
    try repo.git(["commit", "-m", "nested fixture"])
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent("dir"))
    try FileManager.default.createDirectory(at: repo.root.appendingPathComponent("target"), withIntermediateDirectories: true)
    try repo.write("target/file", "keep\n")
    try FileManager.default.createSymbolicLink(atPath: repo.root.appendingPathComponent("dir").path,
      withDestinationPath: "target")
    let selected = try repo.files().filter { $0.path == "dir/file" }
    #expect(selected.count == 1)
    await #expect(throws: GitContractError.self) { try await repo.discard(selected) }
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: repo.root.appendingPathComponent("dir").path) == "target")
    #expect(try repo.read("target/file") == "keep\n")
  }

  @Test func sharedParentsAreStattedOnceBeforeTheSelectedPaths() async throws {
    let repo = try DiscardRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try FileManager.default.createDirectory(
      at: repo.root.appendingPathComponent("a/b"), withIntermediateDirectories: true)
    for path in ["a/one", "a/two", "a/b/three"] { try repo.write(path, "base\n") }
    try repo.git(["add", "--all"])
    try repo.git(["commit", "-m", "nested"])
    for path in ["a/one", "a/two", "a/b/three"] { try repo.write(path, "edit\n") }
    let recorder = StatRecorder()

    _ = try await repo.discard(try repo.files().filter { $0.path.hasPrefix("a/") }, repositoryFiles: recorder)

    #expect(await recorder.paths == ["a", "a/b", "a/b/three", "a/one", "a/two"])
  }

  @Test func obstructedParentAndDirectoryAtPathKeepTheirMessages() async throws {
    let repo = try DiscardRepository()
    defer { try? FileManager.default.removeItem(at: repo.root) }
    try FileManager.default.createDirectory(
      at: repo.root.appendingPathComponent("dir"), withIntermediateDirectories: true)
    try repo.write("dir/file", "base\n")
    try repo.git(["add", "--all"])
    try repo.git(["commit", "-m", "nested"])
    try repo.write("dir/file", "edit\n")
    try repo.write("tracked.txt", "edit\n")
    let selected = try repo.files()

    let parent = StatRecorder(kinds: ["dir": .symlink])
    await #expect {
      try await repo.discard(selected.filter { $0.path == "dir/file" }, repositoryFiles: parent)
    } throws: {
      ($0 as? GitContractError)?.message
        == "A selected file has a symlink or obstructed parent directory. Restore that directory before reverting."
    }

    let directory = StatRecorder(kinds: ["tracked.txt": .directory])
    await #expect {
      try await repo.discard(selected.filter { $0.path == "tracked.txt" }, repositoryFiles: directory)
    } throws: {
      ($0 as? GitContractError)?.message
        == "A selected file is now a directory or cannot be inspected. Move its contents before reverting it."
    }
  }

  @Test func conflictsAndUnsafePathsCannotBeDiscarded() {
    #expect(!GitChangedFile(path: "..").canDiscardChanges)
    #expect(!GitChangedFile(path: "folder/").canDiscardChanges)
    #expect(!GitChangedFile(path: "conflict", status: .conflicted).canDiscardChanges)
    #expect(!GitChangedFile(path: "ignored", status: .ignored).canDiscardChanges)
  }
}

/// Records every stat in call order; paths not in `kinds` report as missing, which every check accepts.
private actor StatRecorder: GitRepositoryFiles {
  private let kinds: [String: GitRepositoryFileInfo.Kind]
  private(set) var paths: [String] = []

  init(kinds: [String: GitRepositoryFileInfo.Kind] = [:]) { self.kinds = kinds }

  func stat(repositoryID: GitRepositoryID, path: String) async throws -> GitRepositoryFileInfo {
    paths.append(path)
    return GitRepositoryFileInfo(kind: kinds[path] ?? .missing)
  }

  func read(repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int) async throws -> Data { Data() }

  func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker, requestID: GitRequestID
  ) async throws -> Bool { false }
}

private struct DiscardRepository: Sendable {
  let root: URL

  init(initialCommit: Bool = true) throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("ibudo-discard-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try git(["init"])
    try git(["config", "user.name", "Ibudo Test"])
    try git(["config", "user.email", "test@example.invalid"])
    if initialCommit {
      try write("tracked.txt", "original\n")
      try write("old.txt", "old\n")
      try git(["add", "--all"])
      try git(["commit", "-m", "fixture"])
    }
  }

  func write(_ path: String, _ content: String) throws {
    try Data(content.utf8).write(to: root.appendingPathComponent(path))
  }
  func read(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
  func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }
  func files() throws -> [GitChangedFile] {
    try GitStatusParser.parseStatus(Data(git(["status", "--porcelain=v2", "-z", "--untracked-files=all"]).utf8),
      repoRoot: root.path).get().workingTree.changedFiles
  }
  func discard(
    _ files: [GitChangedFile], repositoryFiles: (any GitRepositoryFiles)? = nil
  ) async throws -> GitOperationCompletion {
    try await GitRepositoryMutationService(operationQueue: GitOperationQueue()).discardFiles(
      repoRoot: root.path, files: files, operationID: GitOperationID(UUID().uuidString),
      repositoryFiles: repositoryFiles)
  }
  @discardableResult func git(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = ["-C", root.path] + arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
    return String(decoding: output, as: UTF8.self)
  }
}
