import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRepositoryHunkServiceSwiftPMTests")
struct GitRepositoryHunkServiceSwiftPMTests {
  @Test func stagesAndUnstagesSeparatedChangesWithinOneGitHunk() async throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    let deletionOnly = repo.original.replacingOccurrences(of: "line 5\n", with: "")
    let both = deletionOnly.replacingOccurrences(of: "line 8\n", with: "line 8\nterraform\n")
    try repo.write(both)
    let file = try repo.diff()
    #expect(file.hunks?.count == 1)
    let deletion = try #require(file.hunks?.first?.lines.first { $0.kind == .deletion })
    try await repo.apply(file, index: 0, anchorLine: deletion)
    #expect(try repo.git(["show", ":sample.txt"]) == deletionOnly)
    #expect(try repo.read() == both)
    try repo.git(["add", "sample.txt"])
    let staged = try repo.diff(.staged)
    let addition = try #require(staged.hunks?.first?.lines.first { $0.kind == .addition })
    try await repo.apply(staged, index: 0, anchorLine: addition)
    #expect(try repo.git(["show", ":sample.txt"]) == deletionOnly)
    #expect(try repo.read() == both)
  }

  @Test func selectsCompleteReplacementBlockIncludingMissingFinalNewline() async throws {
    for newline in ["\n", ""] {
      for lane in [DiffLaneIdentity.unstaged, .staged] {
        for kind in [DiffLineKind.deletion, .addition] {
          let original = "first\ncontext\nold" + newline
          let changed = "other\ncontext\nnew1\nnew2" + newline
          let repo = try HunkRepository(original: original)
          defer { repo.remove() }
          try repo.write(changed)
          if lane == .staged { try repo.git(["add", "sample.txt"]) }
          let file = try repo.diff(lane)
          let line = try #require(file.hunks?.first?.lines.last { $0.kind == kind })
          try await repo.apply(file, index: 0, anchorLine: line)
          let expected = lane == .unstaged ? "first\ncontext\nnew1\nnew2" + newline : "other\ncontext\nold" + newline
          let actual = try repo.git(["show", ":sample.txt"])
          #expect(actual == expected, "lane=\(lane) kind=\(kind) newline=\(newline.debugDescription)")
          #expect(try repo.read() == changed)
        }
      }
    }
  }

  @Test func selectingLaterAdditionIncludesItsEntireReplacementBlock() async throws {
    let repo = try HunkRepository(original: "old")
    defer { repo.remove() }
    try repo.write("new1\nnew2\n")
    let file = try repo.diff()
    let line = try #require(file.hunks?.first?.lines.first { $0.content == "new2" })
    try await repo.apply(file, index: 0, anchorLine: line)
    let actual = try repo.git(["show", ":sample.txt"])
    #expect(actual == "new1\nnew2\n")
    #expect(try repo.read() == "new1\nnew2\n")
  }

  @Test func preservesEarlierHunkOffsetsAndDuplicateLines() async throws {
    for lane in [DiffLaneIdentity.unstaged, .staged] {
      let repo = try HunkRepository()
      defer { repo.remove() }
      let earlier = repo.original.replacingOccurrences(of: "line 5\n", with: "early\nextra\n")
      let changed = earlier.replacingOccurrences(of: "line 45\n", with: "duplicate\nduplicate\n")
        .replacingOccurrences(of: "line 48\n", with: "separate edit\n")
      try repo.write(changed)
      if lane == .staged { try repo.git(["add", "sample.txt"]) }
      let file = try repo.diff(lane)
      #expect(file.hunks?.count == 2)
      let hunk = try #require(file.hunks?.last)
      let line = try #require(hunk.lines.first { $0.content == "duplicate" })
      try await repo.apply(file, index: 1, anchorLine: line)
      let expected = lane == .unstaged
        ? repo.original.replacingOccurrences(of: "line 45\n", with: "duplicate\nduplicate\n")
        : earlier.replacingOccurrences(of: "line 48\n", with: "separate edit\n")
      #expect(try repo.git(["show", ":sample.txt"]) == expected)
      #expect(try repo.read() == changed)
    }
  }

  @Test func completeAddedAndDeletedHunksPreserveFileSemantics() async throws {
    let repo = try HunkRepository(original: "one\ntwo\nthree\n")
    defer { repo.remove() }
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent(repo.path))
    let deleted = try repo.diff()
    let middle = try #require(deleted.hunks?.first?.lines.first { $0.content == "two" })
    try await repo.apply(deleted, index: 0, anchorLine: middle)
    #expect(try repo.git(["ls-files"]).isEmpty)
    try repo.git(["add", "-u"])
    let stagedDeletion = try repo.diff(.staged)
    let restore = try #require(stagedDeletion.hunks?.first?.lines.first { $0.content == "two" })
    try await repo.apply(stagedDeletion, index: 0, anchorLine: restore)
    #expect(try repo.git(["show", ":sample.txt"]) == repo.original)
    #expect(!FileManager.default.fileExists(atPath: repo.root.appendingPathComponent(repo.path).path))

    let added = try HunkRepository(path: "new.txt")
    defer { added.remove() }
    try added.git(["rm", "--cached", "new.txt"])
    try added.git(["commit", "-m", "remove fixture"])
    try added.write("one\ntwo\nthree\n")
    try added.git(["add", "new.txt"])
    let stagedAddition = try added.diff(.staged)
    let remove = try #require(stagedAddition.hunks?.first?.lines.first { $0.content == "two" })
    try await added.apply(stagedAddition, index: 0, anchorLine: remove)
    #expect(try added.git(["ls-files"]).isEmpty)
    #expect(try added.read() == "one\ntwo\nthree\n")
  }

  @Test func stagesIntentToAddHunkAndPreservesExecutableMode() async throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    try repo.git(["rm", "--cached", "sample.txt"])
    try repo.git(["commit", "-m", "remove fixture"])
    try repo.write("one\ntwo\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o755],
      ofItemAtPath: repo.root.appendingPathComponent(repo.path).path)
    try repo.git(["add", "-N", "sample.txt"])
    let file = try repo.diff()
    let line = try #require(file.hunks?.first?.lines.first { $0.content == "two" })
    try await repo.apply(file, index: 0, anchorLine: line)
    #expect(try repo.git(["show", ":sample.txt"]) == "one\ntwo\n")
    #expect(try repo.git(["ls-files", "--stage"]).hasPrefix("100755"))
    #expect(try repo.read() == "one\ntwo\n")
  }

  @Test func refusesInvalidAndStaleHunkAnchorWithoutChangingIndex() async throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    try repo.write(repo.original.replacingOccurrences(of: "line 5\n", with: "edited\n"))
    let file = try repo.diff()
    let hunk = try #require(file.hunks?.first)
    let context = try #require(hunk.lines.first { $0.kind == .context })
    let tree = try repo.git(["write-tree"])
    await #expect(throws: GitContractError.self) { try await repo.apply(file, index: 0, anchorLine: context) }
    let selected = try #require(hunk.lines.first { $0.kind == .addition })
    try repo.write(repo.original.replacingOccurrences(of: "line 5\n", with: "changed again\n"))
    await #expect(throws: GitContractError.self) { try await repo.apply(file, index: 0, anchorLine: selected) }
    #expect(try repo.git(["write-tree"]) == tree)
  }

  @Test func repeatedHunkOperationsUseRefreshedDiffWithoutLosingOtherChanges() async throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    let changed = repo.original.replacingOccurrences(of: "line 5\n", with: "replacement\nextra\n")
      .replacingOccurrences(of: "line 8\n", with: "")
    try repo.write(changed)
    var applied = 0
    while !repo.gitDiffIsEmpty() {
      let file = try repo.diff()
      let line = try #require(file.hunks?.first?.lines.first { $0.kind == .addition || $0.kind == .deletion })
      try await repo.apply(file, index: 0, anchorLine: line)
      applied += 1
      #expect(try repo.read() == changed)
      guard applied < 10 else { Issue.record("Hunk staging did not converge"); return }
    }
    #expect(try repo.git(["show", ":sample.txt"]) == changed)
    var removed = 0
    while !repo.gitDiffIsEmpty(.staged) {
      let file = try repo.diff(.staged)
      let line = try #require(file.hunks?.first?.lines.first { $0.kind == .addition || $0.kind == .deletion })
      try await repo.apply(file, index: 0, anchorLine: line)
      removed += 1
      #expect(try repo.read() == changed)
      guard removed < 10 else { Issue.record("Hunk unstaging did not converge"); return }
    }
    #expect(try repo.git(["show", ":sample.txt"]) == repo.original)
    #expect(applied == 2)
    #expect(removed == 2)
  }

  @Test func unstagingHunkPreservesRenameModeAndOtherStagedChanges() async throws {
    let repo = try HunkRepository()
    defer { repo.remove() }
    try repo.git(["mv", "sample.txt", "renamed.txt"])
    let changed = repo.original.replacingOccurrences(of: "line 5\n", with: "first edit\n")
      .replacingOccurrences(of: "line 8\n", with: "second edit\n")
    let destination = repo.root.appendingPathComponent("renamed.txt")
    try Data(changed.utf8).write(to: destination)
    try repo.git(["add", "renamed.txt"])
    try repo.git(["update-index", "--chmod=+x", "renamed.txt"])
    let file = try repo.diff(.staged)
    #expect(file.status == .renamed)
    let line = try #require(file.hunks?.first?.lines.first { $0.content == "second edit" })
    try await repo.apply(file, index: 0, anchorLine: line)
    #expect(try repo.git(["show", ":renamed.txt"]) == changed.replacingOccurrences(of: "second edit\n", with: "line 8\n"))
    #expect(try repo.git(["ls-files", "--stage"]).hasPrefix("100755"))
    #expect(try repo.git(["diff", "--cached", "--name-status"]).hasPrefix("R"))
    #expect(try String(contentsOf: destination, encoding: .utf8) == changed)
  }

  @Test func longHunkActsAsOneBlockFromFirstMiddleOrLastLine() async throws {
    let before = (0..<120).map { "old-\($0)\n" }.joined()
    let after = (0..<120).map { "new-\($0)\n" }.joined()
    let original = "start\n" + before + "\nold-tail\nend\n"
    let changed = "start\n" + after + "\nnew-tail\nend\n"
    for lane in [DiffLaneIdentity.unstaged, .staged] {
      for content in ["old-0", "new-60", "new-119"] {
        let repo = try HunkRepository(original: original)
        defer { repo.remove() }
        try repo.write(changed)
        if lane == .staged { try repo.git(["add", "sample.txt"]) }
        let file = try repo.diff(lane)
        #expect(file.hunks?.count == 1)
        let anchor = try #require(file.hunks?.first?.lines.first { $0.content == content })
        try await repo.apply(file, index: 0, anchorLine: anchor)
        let expected = lane == .unstaged ? "start\n" + after + "\nold-tail\nend\n"
          : "start\n" + before + "\nnew-tail\nend\n"
        #expect(try repo.git(["show", ":sample.txt"]) == expected)
        #expect(try repo.read() == changed)
      }
    }
  }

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
  let original: String

  init(path: String = "sample.txt", original: String = (1...60).map { "line \($0)\n" }.joined()) throws {
    self.path = path
    self.original = original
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
  func gitDiffIsEmpty(_ lane: DiffLaneIdentity = .unstaged) -> Bool {
    (try? git(["diff"] + (lane == .staged ? ["--cached"] : []) + ["--numstat"])) == ""
  }
  func apply(_ file: DiffFile, index: Int, anchorLine: DiffLine? = nil) async throws {
    let operationID = GitOperationID(UUID().uuidString)
    let completion = try await GitRepositoryMutationService(operationQueue: GitOperationQueue()).applyHunk(
      repoRoot: root.path, file: file, hunk: try #require(file.hunks?[index]),
      operationID: operationID, requestID: GitRequestID(operationID.rawValue), anchorLine: anchorLine)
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
