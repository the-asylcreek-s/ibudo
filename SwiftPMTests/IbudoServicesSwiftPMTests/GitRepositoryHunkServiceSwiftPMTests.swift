import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRepositoryHunkServiceSwiftPMTests")
struct GitRepositoryHunkServiceSwiftPMTests {
  @Test func stagesOneHunkAndUnstagesItWithoutWritingWorkingTree() async throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    let changed = repo.original.replacingOccurrences(of: "line 5\n", with: "first edit\nextra line\n")
      .replacingOccurrences(of: "line 45\n", with: "second edit\n")
    try repo.write(changed)
    let file = try repo.diff()
    #expect(file.hunks?.count == 2)
    try await repo.apply(file, index: 0)
    #expect(try repo.git(["show", ":sample.txt"]).contains("first edit\nextra line"))
    #expect(try !repo.git(["show", ":sample.txt"]).contains("second edit"))
    #expect(try repo.read() == changed)
    let staged = try repo.diff(.staged)
    try await repo.apply(staged, index: 0)
    #expect(try repo.git(["show", ":sample.txt"]) == repo.original)
    #expect(try repo.read() == changed)
  }

  @Test func unstagesSecondHunkWhileRetainingFirstAndUnstagedEdits() async throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    let staged = repo.original.replacingOccurrences(of: "line 5\n", with: "first edit\nextra line\n")
      .replacingOccurrences(of: "line 45\n", with: "second edit\n")
    try repo.write(staged)
    try repo.git(["add", "sample.txt"])
    let working = staged + "not staged\n"
    try repo.write(working)
    try await repo.apply(try repo.diff(.staged), index: 1)
    let index = try repo.git(["show", ":sample.txt"])
    #expect(index.contains("first edit\nextra line"))
    #expect(!index.contains("second edit"))
    #expect(!index.contains("not staged"))
    #expect(try repo.read() == working)
  }

  @Test func refusesStaleHunkWithoutChangingIndex() async throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    try repo.write(repo.original.replacingOccurrences(of: "line 5\n", with: "first edit\n"))
    let file = try repo.diff()
    try repo.write(repo.original.replacingOccurrences(of: "line 5\n", with: "changed again\n"))
    let index = try repo.git(["write-tree"])
    await #expect(throws: GitContractError.self) { try await repo.apply(file, index: 0) }
    #expect(try repo.git(["write-tree"]) == index)
  }

  @Test func preservesNoFinalNewlineAndLiteralPaths() async throws {
    for path in ["sample.txt", "a space\"é*.txt", ":(glob)literal.txt", "issue-120000.txt"] {
      let repo = try HunkRepository(path: path)
      defer { repo.remove() }
      let content = "replacement without final newline"
      try repo.write(content)
      try await repo.apply(try repo.diff(), index: 0)
      #expect(try repo.git(["show", ":" + path]) == content)
      try await repo.apply(try repo.diff(.staged), index: 0)
      #expect(try repo.git(["show", ":" + path]) == repo.original)
      #expect(try repo.read() == content)
    }
  }

  @Test func preservesStagedRenameWhenUnstagingContent() async throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    try repo.git(["mv", "sample.txt", "renamed.txt"])
    let content = repo.original.replacingOccurrences(of: "line 5\n", with: "edited\n")
    try Data(content.utf8).write(to: repo.root.appendingPathComponent("renamed.txt"))
    try repo.git(["add", "renamed.txt"])
    let file = try repo.diff(.staged)
    #expect(file.status == .renamed)
    try await repo.apply(file, index: 0)
    let indexed = try repo.git(["show", ":renamed.txt"])
    let status = try repo.git(["diff", "--cached", "--name-status"])
    #expect(indexed == repo.original)
    #expect(status.hasPrefix("R100"))
    #expect(try String(contentsOf: repo.root.appendingPathComponent("renamed.txt"), encoding: .utf8) == content)
  }

  @Test func stagesDeletionAndUnstagesAddition() async throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent(repo.path))
    try await repo.apply(try repo.diff(), index: 0)
    #expect(try repo.git(["ls-files"]).isEmpty)
    try await repo.apply(try repo.diff(.staged), index: 0)
    #expect(try repo.git(["show", ":sample.txt"]) == repo.original)
    #expect(!FileManager.default.fileExists(atPath: repo.root.appendingPathComponent(repo.path).path))
    try repo.write("new file\n")
    try repo.git(["rm", "--cached", "sample.txt"])
    try repo.git(["commit", "-m", "remove"])
    try repo.git(["add", "sample.txt"])
    try await repo.apply(try repo.diff(.staged), index: 0)
    #expect(try repo.git(["ls-files"]).isEmpty)
    #expect(try repo.read() == "new file\n")
  }

  @Test func contextExpansionRetainsOriginalStagingBoundaries() throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    try repo.write(repo.original.replacingOccurrences(of: "line 5\n", with: "first edit\n")
      .replacingOccurrences(of: "line 45", with: "second edit"))
    let original = try repo.diff()
    let expanded = try repo.diff(context: 100)
    let sections = DiffHunkSection.sections(displayed: try #require(expanded.hunks?.first), originals: original.hunks ?? [])
    #expect(sections.count == 2)
    #expect(sections.compactMap(\.original) == original.hunks)
    #expect(sections.flatMap { $0.displayed.lines } == expanded.hunks?.flatMap(\.lines))
    #expect(sections[0].displayed.lines.contains { $0.content == "first edit" })
    #expect(!sections[0].displayed.lines.contains { $0.content == "second edit" })
  }
}

private struct HunkRepository: Sendable {
  let root: URL
  let path: String
  let original = (1...60).map { "line \($0)\n" }.joined()

  init(path: String = "sample.txt") throws {
    self.path = path
    root = FileManager.default.temporaryDirectory.appendingPathComponent("ibudo-hunk-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try git(["init"])
    try git(["config", "user.name", "Ibudo Test"])
    try git(["config", "user.email", "test@example.invalid"])
    try write(original)
    try git(["add", "--all"])
    try git(["commit", "-m", "fixture"])
  }
  func remove() { try? FileManager.default.removeItem(at: root) }
  func write(_ value: String) throws { try Data(value.utf8).write(to: root.appendingPathComponent(path)) }
  func read() throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
  func diff(_ lane: DiffLaneIdentity = .unstaged, context: Int = 3) throws -> DiffFile {
    let raw = try git(["diff", "--no-ext-diff", "--no-textconv", "--no-color", "--full-index", "--find-renames",
      "--find-copies-harder", "--unified=\(context)", "--src-prefix=a/", "--dst-prefix=b/"]
      + (lane == .staged ? ["--cached"] : []))
    return try #require(GitUnifiedPatchParser().parse(Data(raw.utf8), lane: lane, generation: 0,
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0)).files.first)
  }
  func apply(_ file: DiffFile, index: Int) async throws {
    let operationID = GitOperationID(UUID().uuidString)
    let completion = try await GitRepositoryMutationService(operationQueue: GitOperationQueue()).applyHunk(
      repoRoot: root.path, file: file, hunk: try #require(file.hunks?[index]),
      operationID: operationID, requestID: GitRequestID(operationID.rawValue))
    #expect(completion.commandStartedDisposition == .succeeded)
  }
  @discardableResult func git(_ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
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
