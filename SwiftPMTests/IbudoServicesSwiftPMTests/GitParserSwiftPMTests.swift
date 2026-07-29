import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitParserSwiftPMTests")
struct GitParserSwiftPMTests {
  @Test
  func cleanStatusFixtureParsesBranchAndEmptyWorkingTree() throws {
    let parsed = try Self.parseStatus(
      """
      # branch.oid 1111111111111111111111111111111111111111
      # branch.head main
      """
    )

    #expect(parsed.branch == GitBranchSnapshot(currentName: "main"))
    #expect(parsed.workingTree == GitWorkingTreeSnapshot())
  }

  @Test
  func statusFixtureParsesAllTrackedBuckets() throws {
    let parsed = try Self.parseStatus(
      records: [
        "# branch.head main",
        "1 A. N... 100644 100644 100644 0000000000000000000000000000000000000000 1111111111111111111111111111111111111111 Sources/Staged.swift",
        "1 .M N... 100644 100644 100644 1111111111111111111111111111111111111111 1111111111111111111111111111111111111111 Sources/Unstaged.swift",
        "1 M. N... 100644 100644 100644 1111111111111111111111111111111111111111 2222222222222222222222222222222222222222 Sources/DeletedInWorktree.swift",
        "1 .D N... 100644 100644 000000 1111111111111111111111111111111111111111 1111111111111111111111111111111111111111 Sources/Deleted.swift",
        "1 M. N... 100644 100644 100644 1111111111111111111111111111111111111111 2222222222222222222222222222222222222222 Sources/Partial.swift",
        "1 .M N... 100644 100644 100644 2222222222222222222222222222222222222222 2222222222222222222222222222222222222222 Sources/Partial.swift",
      ]
    )

    #expect(try Self.file("Sources/Staged.swift", in: parsed).bucket == .staged)
    #expect(try Self.file("Sources/Staged.swift", in: parsed).stagedState == .added)
    #expect(try Self.file("Sources/Unstaged.swift", in: parsed).bucket == .unstaged)
    #expect(try Self.file("Sources/Unstaged.swift", in: parsed).unstagedState == .modified)
    #expect(try Self.file("Sources/DeletedInWorktree.swift", in: parsed).bucket == .staged)
    #expect(try Self.file("Sources/DeletedInWorktree.swift", in: parsed).stagedState == .modified)
    #expect(try Self.file("Sources/Deleted.swift", in: parsed).bucket == .deleted)
    #expect(try Self.file("Sources/Deleted.swift", in: parsed).unstagedState == .deleted)
    #expect(try Self.file("Sources/Partial.swift", in: parsed).bucket == .partiallyStaged)
    #expect(try Self.file("Sources/Partial.swift", in: parsed).stagedState == .modified)
    #expect(try Self.file("Sources/Partial.swift", in: parsed).unstagedState == .modified)
    #expect(parsed.workingTree.statusBuckets.contains(.partiallyStaged))
  }

  @Test
  func statusFixtureParsesUntrackedIgnoredRenamedAndConflictedRecords() throws {
    let parsed = try Self.parseStatus(
      data: Self.statusData(
        records: [
          "# branch.head feature/git",
          "? Scratch/New File.swift",
          "! .build/ignored.o",
          "2 R. N... 100644 100644 100644 1111111111111111111111111111111111111111 2222222222222222222222222222222222222222 R100 Sources/New Name.swift",
          "Sources/Old Name.swift",
          "u UU N... 100644 100644 100644 100644 1111111111111111111111111111111111111111 2222222222222222222222222222222222222222 3333333333333333333333333333333333333333 Sources/Conflict.swift",
        ]
      )
    )

    #expect(try Self.file("Scratch/New File.swift", in: parsed).bucket == .untracked)
    #expect(try Self.file(".build/ignored.o", in: parsed).bucket == .ignored)
    #expect(try Self.file("Sources/New Name.swift", in: parsed).bucket == .renamed)
    #expect(try Self.file("Sources/New Name.swift", in: parsed).oldPath == "Sources/Old Name.swift")
    #expect(try Self.file("Sources/New Name.swift", in: parsed).status == .renamed)
    #expect(try Self.file("Sources/Conflict.swift", in: parsed).bucket == .conflicted)
    #expect(try Self.file("Sources/Conflict.swift", in: parsed).conflict?.kind == .bothModified)
  }

  @Test
  func statusFixtureParsesDetachedHeadUpstreamAheadBehindAndNoUpstream() throws {
    let detached = try Self.parseStatus(
      records: [
        "# branch.oid 1234567890abcdef1234567890abcdef12345678",
        "# branch.head (detached)",
      ]
    )
    let tracking = try Self.parseStatus(
      records: [
        "# branch.head main",
        "# branch.upstream origin/main",
        "# branch.ab +3 -2",
      ]
    )
    let noUpstream = try Self.parseStatus(records: ["# branch.head local-only"])

    #expect(detached.branch.currentName == nil)
    #expect(detached.branch.isDetached)
    #expect(detached.branch.detachedHeadOID == "1234567890abcdef1234567890abcdef12345678")
    #expect(tracking.branch.currentName == "main")
    #expect(tracking.branch.upstreamName == "origin/main")
    #expect(tracking.branch.aheadCount == 3)
    #expect(tracking.branch.behindCount == 2)
    #expect(tracking.branch.detachedHeadOID == nil)
    #expect(noUpstream.branch.upstreamName == nil)
  }

  @Test
  func historyFixtureParsesEmptyAndBoundedRecords() throws {
    #expect(try Self.parseHistory("") == [])

    let entries = try Self.parseHistory(fields: [[
      "abcdef123456abcdef123456abcdef123456abcd",
      "1111111111111111111111111111111111111111 2222222222222222222222222222222222222222",
      "Ada Lovelace",
      "ada@example.com",
      "2026-07-06T10:11:12+01:00",
      "Add parser",
    ]])

    #expect(entries.count == 1)
    #expect(entries[0].hash == "abcdef123456abcdef123456abcdef123456abcd")
    #expect(entries[0].parents == [
      "1111111111111111111111111111111111111111",
      "2222222222222222222222222222222222222222",
    ])
    #expect(entries[0].shortHash == "abcdef1")
    #expect(entries[0].authorName == "Ada Lovelace")
    #expect(entries[0].authorEmail == "ada@example.com")
    #expect(entries[0].authoredAt == ISO8601DateFormatter().date(from: "2026-07-06T10:11:12+01:00"))
    #expect(entries[0].subject == "Add parser")
  }

  @Test
  func stashFixtureParsesEmptyAndBoundedRecords() throws {
    #expect(try Self.parseStash("") == [])

    let entries = try Self.parseStash(fields: [[
      "stash@{0}",
      "abcdef123456abcdef123456abcdef123456abcd",
      "WIP on main: subject",
      "2026-07-06T10:11:12+01:00",
    ]])

    #expect(entries == [
      GitStashEntry(
        ref: "stash@{0}",
        index: 0,
        objectID: try GitObjectID("abcdef123456abcdef123456abcdef123456abcd"),
        subject: "WIP on main: subject",
        branchName: "main",
        createdAt: ISO8601DateFormatter().date(from: "2026-07-06T10:11:12+01:00")
      )
    ])
  }

  @Test
  func stashFixturePreservesGitOrderAndAllowsMissingOptionalMetadata() throws {
    let entries = try Self.parseStash(fields: [
      ["stash@{0}", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "newest", ""],
      [
        "stash@{1}", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
        "On feature/test: older", "2026-07-05T09:00:00Z",
      ],
    ])

    #expect(entries.map(\.ref) == ["stash@{0}", "stash@{1}"])
    #expect(entries[0].branchName == nil)
    #expect(entries[0].createdAt == nil)
    #expect(entries[1].branchName == "feature/test")
  }

  @Test(arguments: [
    "x unsupported",
    "1 M. too-short",
    "1 .. N... 100644 100644 100644 hH hI Sources/Unchanged.swift",
    "2 R. N... 100644 100644 100644 hH hI R100 NewOnly.swift",
    "2 R. N... 100644 100644 100644 hH hI C100 NewOnly.swift",
    "2 R. N... 100644 100644 100644 hH hI Rabc NewOnly.swift",
    "u ZZ N... 100644 100644 100644 100644 h1 h2 h3 File.swift",
    "u UU N... 100644 100644 100644 100644 h1 h2 File.swift",
  ])
  func malformedStatusReturnsParseFailed(record: String) {
    let result = GitStatusParser.parseStatus(Self.statusData(records: [record]), repoRoot: "/repo")

    Self.expectParseFailed(result.error)
  }

  @Test
  func malformedMetadataTokenCountsReturnParseFailed() {
    let history = GitHistoryParser.parseHistory(
      Self.nulData(["hash", "parents", "author"]),
      repoRoot: "/repo"
    )
    let stash = GitStashParser.parseStash(
      Self.nulData(["stash@{0}", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "subject"]),
      repoRoot: "/repo"
    )

    Self.expectParseFailed(history.error)
    Self.expectParseFailed(stash.error)
  }

  @Test
  func malformedHistoryTimestampReturnsParseFailed() {
    let invalid = GitHistoryParser.parseHistory(
      Self.nulData(["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "", "Author", "author@example.com", "not-a-date", "Subject"]),
      repoRoot: "/repo"
    )
    let empty = GitHistoryParser.parseHistory(
      Self.nulData(["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "", "Author", "author@example.com", "", "Subject"]),
      repoRoot: "/repo"
    )

    Self.expectParseFailed(invalid.error)
    Self.expectParseFailed(empty.error)
  }

  @Test
  func classifierConstructorsProduceStableErrorsAndBoundedMessages() {
    let oversized = String(repeating: "x", count: 400)
    let commandFailed = GitErrorClassifier.commandFailed(
      repoRoot: "/repo",
      originalPath: "/repo/file.swift",
      operationFamily: .status,
      message: oversized,
      redactedCommandSummary: "git -C /repo status"
    )
    let staleResult = GitErrorClassifier.staleResult(
      repoRoot: "/repo",
      originalPath: "/repo/file.swift",
      operationFamily: .refresh,
      message: oversized,
      redactedCommandSummary: "git -C /repo status"
    )
    let operationBusy = GitErrorClassifier.operationBusy(
      repoRoot: "/repo",
      originalPath: "/repo/file.swift",
      operationFamily: .commit,
      message: oversized
    )

    #expect(commandFailed.code == .commandFailed)
    #expect(commandFailed.repoRoot == "/repo")
    #expect(commandFailed.originalPath == "/repo/file.swift")
    #expect(commandFailed.operationFamily == .status)
    #expect(commandFailed.diagnosticCode == "git_command_failed")
    #expect(commandFailed.retrySuitability == .retryable)
    #expect(commandFailed.message.count == GitContractError.maxMessageLength)
    #expect(commandFailed.redactedCommandSummary == "git status repo=repo")

    #expect(staleResult.code == .staleResult)
    #expect(staleResult.diagnosticCode == "git_stale_result")
    #expect(staleResult.retrySuitability == .retryable)
    #expect(staleResult.message.count == GitContractError.maxMessageLength)
    #expect(staleResult.redactedCommandSummary == "git status repo=repo")

    #expect(operationBusy.code == .operationBusy)
    #expect(operationBusy.diagnosticCode == "git_operation_busy")
    #expect(operationBusy.retrySuitability == .retryAfterUserAction)
    #expect(operationBusy.message.count == GitContractError.maxMessageLength)
    #expect(operationBusy.redactedCommandSummary == nil)
  }

  @Test(arguments: [
    "stash@{x}", "stash@{-1}", "stash@{+1}", "stash@{01}", "stash@{00}",
    "stash@{}", "refs/stash",
  ])
  func malformedStashSelectorReturnsParseFailed(selector: String) {
    let result = GitStashParser.parseStash(
      Self.nulData([selector, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "subject", ""]),
      repoRoot: "/repo"
    )

    Self.expectParseFailed(result.error)
  }

  @Test(arguments: ["", "abcdef123456", String(repeating: "g", count: 40)])
  func malformedStashObjectIDReturnsParseFailed(objectID: String) {
    let data = Self.nulData(["stash@{0}", objectID, "subject", ""])

    switch GitStashParser.parseStash(data, repoRoot: "/repo") {
    case .success:
      Issue.record("Expected malformed stash object ID to fail")
    case .failure(let error):
      #expect(error.code == .parseFailed)
    }
  }

  @Test
  func malformedStashDateAndOverBoundedRowsReturnParseFailed() {
    let malformedDate = GitStashParser.parseStash(
      Self.nulData(["stash@{0}", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "subject", "yesterday"]),
      repoRoot: "/repo",
      maximumCount: 1
    )
    let overBound = GitStashParser.parseStash(
      Self.nulData([
        "stash@{0}", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "one", "",
        "stash@{1}", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "two", "",
      ]),
      repoRoot: "/repo",
      maximumCount: 1
    )

    Self.expectParseFailed(malformedDate.error)
    Self.expectParseFailed(overBound.error)
  }

  @Test(arguments: ["", "abcdef123456", String(repeating: "g", count: 40)])
  func malformedHistoryObjectIDReturnsParseFailed(objectID: String) {
    let data = Self.nulData([
      objectID, "", "Ada", "", "2026-07-06T10:11:12+01:00", "Subject",
    ])

    switch GitHistoryParser.parseHistory(data, repoRoot: "/repo") {
    case .success:
      Issue.record("Expected malformed history object ID to fail")
    case .failure(let error):
      #expect(error.code == .parseFailed)
    }
  }

  @Test
  func reservedSeparatorsInsideHistoryAndStashSubjectsReturnParseFailed() {
    for separator in [GitParseFormat.fieldSeparator, GitParseFormat.recordSeparator] {
      let history = GitHistoryParser.parseHistory(
        Self.nulData([
          "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "", "Ada", "",
          "2026-07-06T10:11:12+01:00", "subject\(separator)forged",
        ]),
        repoRoot: "/repo"
      )
      let stash = GitStashParser.parseStash(
        Self.nulData([
          "stash@{0}", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
          "subject\(separator)forged", "",
        ]),
        repoRoot: "/repo"
      )

      Self.expectParseFailed(history.error)
      Self.expectParseFailed(stash.error)
    }
  }

  @Test
  func realRepositoryStatusMatchesFixtureStates() async throws {
    let repo = try ParserTemporaryGitRepository()
    defer { try? repo.remove() }

    try repo.write("staged.txt", "staged\n")
    try repo.git(["add", "staged.txt"])
    try repo.write("unstaged.txt", "unstaged\n")
    try repo.write("tracked.txt", "changed\n")

    let parsed = try await repo.parseStatus()

    #expect(try Self.file("staged.txt", in: parsed).bucket == .staged)
    #expect(try Self.file("staged.txt", in: parsed).stagedState == .added)
    #expect(try Self.file("tracked.txt", in: parsed).bucket == .unstaged)
    #expect(try Self.file("tracked.txt", in: parsed).unstagedState == .modified)
    #expect(try Self.file("unstaged.txt", in: parsed).bucket == .untracked)
  }

  @Test
  func realRepositoryConflictStatusMatchesFixtureState() async throws {
    let repo = try ParserTemporaryGitRepository()
    defer { try? repo.remove() }

    try repo.git(["checkout", "-b", "conflict-left"])
    try repo.write("tracked.txt", "left\n")
    try repo.git(["commit", "-am", "Left change"])
    try repo.git(["checkout", "main"])
    try repo.git(["checkout", "-b", "conflict-right"])
    try repo.write("tracked.txt", "right\n")
    try repo.git(["commit", "-am", "Right change"])
    do {
      try repo.git(["merge", "conflict-left"])
    } catch {}

    let parsed = try await repo.parseStatus()
    let conflict = try #require(parsed.workingTree.changedFiles.first { $0.path == "tracked.txt" })

    #expect(conflict.bucket == .conflicted)
    #expect(conflict.status == .conflicted)
    #expect(conflict.conflict?.kind == .bothModified)
  }

  @Test
  func realRepositoryHistoryParsesOneCommit() async throws {
    let repo = try ParserTemporaryGitRepository()
    defer { try? repo.remove() }

    let entries = try await repo.parseHistory(maxCount: 1)

    #expect(entries.count == 1)
    #expect(entries[0].authorName == "Ibudo Test")
    #expect(entries[0].authorEmail == "ibudo@example.com")
    #expect(entries[0].subject == "Initial commit")
    #expect(entries[0].hash.isEmpty == false)
  }

  @Test
  func realRepositoryStashParsesOneEntry() async throws {
    let repo = try ParserTemporaryGitRepository()
    defer { try? repo.remove() }

    try repo.write("tracked.txt", "stashed\n")
    try repo.git(["stash", "push", "-m", "parser stash"])

    let entries = try await repo.parseStash(maxCount: 1)

    #expect(entries.count == 1)
    #expect(entries[0].ref == "stash@{0}")
    #expect(entries[0].index == 0)
    #expect(entries[0].hash.isEmpty == false)
    #expect(entries[0].subject.contains("parser stash"))
  }

  private static func parseStatus(_ body: String) throws -> (branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot) {
    try Self.parseStatus(data: Data(body.split(separator: "\n").map(String.init).joined(separator: "\0").utf8) + Data([0]))
  }

  private static func parseStatus(records: [String]) throws -> (branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot) {
    try Self.parseStatus(data: Self.statusData(records: records))
  }

  private static func parseStatus(data: Data) throws -> (branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot) {
    switch GitStatusParser.parseStatus(data, repoRoot: "/repo") {
    case .success(let parsed):
      return parsed
    case .failure(let error):
      throw error
    }
  }

  private static func parseHistory(_ string: String) throws -> [GitHistoryEntry] {
    switch GitHistoryParser.parseHistory(Data(string.utf8), repoRoot: "/repo") {
    case .success(let entries):
      return entries
    case .failure(let error):
      throw error
    }
  }

  private static func parseHistory(fields: [[String]]) throws -> [GitHistoryEntry] {
    switch GitHistoryParser.parseHistory(
      Self.nulData(fields.flatMap { $0 }),
      repoRoot: "/repo"
    ) {
    case .success(let entries):
      return entries
    case .failure(let error):
      throw error
    }
  }

  private static func parseStash(_ string: String) throws -> [GitStashEntry] {
    switch GitStashParser.parseStash(Data(string.utf8), repoRoot: "/repo") {
    case .success(let entries):
      return entries
    case .failure(let error):
      throw error
    }
  }

  private static func parseStash(fields: [[String]]) throws -> [GitStashEntry] {
    switch GitStashParser.parseStash(
      Self.nulData(fields.flatMap { $0 }),
      repoRoot: "/repo"
    ) {
    case .success(let entries):
      return entries
    case .failure(let error):
      throw error
    }
  }

  private static func nulData(_ fields: [String]) -> Data {
    Data((fields.joined(separator: "\0") + "\0").utf8)
  }

  private static func statusData(records: [String]) -> Data {
    Data(records.joined(separator: "\0").utf8) + Data([0])
  }

  private static func file(
    _ path: String,
    in parsed: (branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot)
  ) throws -> GitChangedFile {
    try #require(parsed.workingTree.changedFiles.first { $0.path == path })
  }

  private static func expectParseFailed(_ error: GitContractError?) {
    #expect(error?.code == .parseFailed)
    #expect(error?.repoRoot == "/repo")
    #expect(error?.retrySuitability == .notRetryable)
    #expect((error?.message.count ?? 0) <= GitContractError.maxMessageLength)
  }
}

private struct ParserTemporaryGitRepository {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-git-parser-\(UUID().uuidString)", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try git(["init"])
      try git(["config", "user.name", "Ibudo Test"])
      try git(["config", "user.email", "ibudo@example.com"])
      try write("tracked.txt", "initial\n")
      try git(["add", "tracked.txt"])
      try git(["commit", "-m", "Initial commit"])
    } catch {
      try? remove()
      throw error
    }
  }

  func write(_ path: String, _ body: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try Data(body.utf8).write(to: url)
  }

  func parseStatus() async throws -> (branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot) {
    let result = try gitOutput([
      "status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--ignored=matching",
    ])
    switch GitStatusParser.parseStatus(result, repoRoot: root.path) {
    case .success(let parsed):
      return parsed
    case .failure(let error):
      throw error
    }
  }

  func parseHistory(maxCount: Int) async throws -> [GitHistoryEntry] {
    let result = try gitOutput([
      "log",
      "-z",
      "--max-count=\(maxCount)",
      "--date=iso-strict",
      "--format=\(GitParseFormat.historyPrettyFormat)",
    ])
    switch GitHistoryParser.parseHistory(result, repoRoot: root.path) {
    case .success(let entries):
      return entries
    case .failure(let error):
      throw error
    }
  }

  func parseStash(maxCount: Int) async throws -> [GitStashEntry] {
    let result = try gitOutput([
      "stash",
      "list",
      "-z",
      "--max-count=\(maxCount)",
      "--format=\(GitParseFormat.stashPrettyFormat)",
    ])
    switch GitStashParser.parseStash(result, repoRoot: root.path) {
    case .success(let entries):
      return entries
    case .failure(let error):
      throw error
    }
  }

  func git(_ arguments: [String]) throws {
    _ = try gitOutput(arguments)
  }

  func gitOutput(_ arguments: [String]) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "-C", root.path] + arguments
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    if process.terminationStatus == 0 {
      return output
    }
    let message = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    throw ParserGitTestFailure(message)
  }

  func remove() throws {
    try FileManager.default.removeItem(at: root)
  }
}

private struct ParserGitTestFailure: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}

private extension Result where Failure == GitContractError {
  var error: GitContractError? {
    if case .failure(let error) = self {
      return error
    }
    return nil
  }
}
