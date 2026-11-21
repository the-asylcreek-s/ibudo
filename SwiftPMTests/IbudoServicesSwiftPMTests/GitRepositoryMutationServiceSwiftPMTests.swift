import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRepositoryMutationServiceSwiftPMTests")
struct GitRepositoryMutationServiceSwiftPMTests {
  @Test
  func amendRejectsAnotherBranchAtTheSameCommit() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    let head = try GitObjectID(repo.gitString(["rev-parse", "HEAD"]).trimmingCharacters(in: .newlines))
    try repo.git(["checkout", "-b", "other"])
    try repo.write("tracked.txt", "staged amendment\n")
    try repo.git(["add", "tracked.txt"])
    do {
      _ = try await Self.service().commit(repoRoot: repo.root.path, message: "Wrong branch",
        operationID: GitOperationID("switched-amend"), amend: true, expectedHead: head, expectedBranch: "main")
      Issue.record("Amend accepted another branch")
    } catch let error as GitContractError {
      #expect(error.diagnosticCode == "git_amend_head_changed")
    }
    #expect(try repo.gitString(["rev-parse", "HEAD"]).trimmingCharacters(in: .newlines) == head.rawValue)
    #expect(try repo.cachedNames() == ["tracked.txt"])
  }

  @Test
  func amendRejectsChangedHeadWithoutChangingIndexOrCommit() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    let oldHead = try GitObjectID(repo.gitString(["rev-parse", "HEAD"]).trimmingCharacters(in: .newlines))
    try repo.git(["commit", "--allow-empty", "-m", "External commit"])
    let currentHead = try repo.gitString(["rev-parse", "HEAD"])
    try repo.write("tracked.txt", "staged amendment\n")
    try repo.git(["add", "tracked.txt"])
    do {
      _ = try await Self.service().commit(repoRoot: repo.root.path, message: "Wrong target",
        operationID: GitOperationID("stale-amend"), amend: true, expectedHead: oldHead, expectedBranch: "main")
      Issue.record("Amend accepted a changed HEAD")
    } catch let error as GitContractError {
      #expect(error.diagnosticCode == "git_amend_head_changed")
    }
    #expect(try repo.gitString(["rev-parse", "HEAD"]) == currentHead)
    #expect(try repo.cachedNames() == ["tracked.txt"])
  }

  @Test
  func amendReplacesHeadWithOnlyStagedContent() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    let oldHead = try repo.gitString(["rev-parse", "HEAD"])
    let oldCount = try repo.gitString(["rev-list", "--count", "HEAD"])
    try repo.write("tracked.txt", "staged amendment\n")
    try repo.git(["add", "tracked.txt"])
    try repo.write("tracked.txt", "unstaged followup\n")
    try repo.write("untracked.txt", "keep untracked\n")
    let service = Self.service()

    let completion = try await service.commit(repoRoot: repo.root.path, message: "Amended subject",
      operationID: GitOperationID("amend-staged"), amend: true,
      expectedHead: try GitObjectID(oldHead.trimmingCharacters(in: .newlines)), expectedBranch: "main")

    #expect(try repo.gitString(["rev-parse", "HEAD"]) != oldHead)
    #expect(try repo.gitString(["rev-list", "--count", "HEAD"]) == oldCount)
    #expect(try repo.gitString(["log", "-1", "--format=%s"]).trimmingCharacters(in: .newlines) == "Amended subject")
    #expect(try repo.gitString(["show", "HEAD:tracked.txt"]) == "staged amendment\n")
    #expect(try repo.read("tracked.txt") == "unstaged followup\n")
    #expect(try repo.read("untracked.txt") == "keep untracked\n")
    #expect(try repo.cachedNames().isEmpty)
    #expect(completion.refreshDomains == [.branch, .status, .history])
  }

  @Test
  func commitAllowsHooksLongerThanIndexMutationTimeout() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "commit with hook\n")
    try repo.git(["add", "tracked.txt"])
    try repo.write(".git/hooks/pre-commit", "#!/bin/sh\nsleep 6\n")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700],
      ofItemAtPath: repo.root.appendingPathComponent(".git/hooks/pre-commit").path
    )
    let service = GitRepositoryMutationService(operationQueue: GitOperationQueue())

    _ = try await service.commit(
      repoRoot: repo.root.path,
      message: "Commit after hook",
      operationID: GitOperationID("slow-hook")
    )

    #expect(try repo.gitString(["log", "-1", "--format=%s"]).trimmingCharacters(in: .newlines)
      == "Commit after hook")
    #expect(try repo.cachedNames().isEmpty)
  }

  @Test
  func stageAndUnstageFilesMutateAllSelectedPathsInOneRequest() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("first.txt", "first change\n")
    try repo.write("second.txt", "second change\n")
    try repo.write("decoy.txt", "decoy change\n")
    let service = Self.service()
    let files = [
      GitChangedFile(
        path: "first.txt", status: .modified, unstagedState: .modified, bucket: .unstaged),
      GitChangedFile(
        path: "second.txt", status: .modified, unstagedState: .modified, bucket: .unstaged),
    ]

    _ = try await service.stageFiles(
      repoRoot: repo.root.path,
      files: files,
      operationID: GitOperationID("stage-files")
    )

    #expect(try repo.cachedNames() == ["first.txt", "second.txt"])

    _ = try await service.unstageFiles(
      repoRoot: repo.root.path,
      files: files,
      operationID: GitOperationID("unstage-files")
    )

    #expect(try repo.cachedNames().isEmpty)
    #expect(try repo.read("decoy.txt") == "decoy change\n")
  }

  @Test
  func stageAllAndUnstageAllPreserveWorkingTreeContent() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "tracked change\n")
    try repo.write("untracked.txt", "untracked\n")
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent("deleted.txt"))
    let service = Self.service()

    let stageCompletion = try await service.stageAll(
      repoRoot: repo.root.path,
      operationID: GitOperationID("stage-all")
    )

    #expect(stageCompletion.refreshDomains == [.status])
    #expect(try repo.cachedNames() == ["deleted.txt", "tracked.txt", "untracked.txt"])

    let unstageCompletion = try await service.unstageAll(
      repoRoot: repo.root.path,
      operationID: GitOperationID("unstage-all")
    )

    #expect(unstageCompletion.refreshDomains == [.status])
    #expect(try repo.cachedNames().isEmpty)
    #expect(try repo.read("tracked.txt") == "tracked change\n")
    #expect(try repo.read("untracked.txt") == "untracked\n")
    #expect(
      FileManager.default.fileExists(
        atPath: repo.root.appendingPathComponent("deleted.txt").path
      ) == false
    )
  }

  @Test
  func stageUpdatesIndexForTrackedAndUntrackedFiles() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "tracked change\n")
    try repo.write("untracked.txt", "new file\n")
    let service = Self.service()

    let trackedCompletion = try await service.stageFile(
      repoRoot: repo.root.path,
      file: GitChangedFile(
        path: "tracked.txt", status: .modified, unstagedState: .modified, bucket: .unstaged),
      operationID: GitOperationID("stage-tracked")
    )
    let untrackedCompletion = try await service.stageFile(
      repoRoot: repo.root.path,
      file: GitChangedFile(
        path: "untracked.txt", status: .untracked, unstagedState: .untracked, bucket: .untracked),
      operationID: GitOperationID("stage-untracked")
    )

    #expect(trackedCompletion.refreshDomains == [.status])
    #expect(untrackedCompletion.refreshDomains == [.status])
    #expect(try repo.cachedNames() == ["tracked.txt", "untracked.txt"])
  }

  @Test
  func unstagePreservesWorkingTreeContentForTrackedUntrackedDeletedAndPartiallyStagedFiles()
    async throws
  {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "staged tracked\n")
    try repo.write("new.txt", "staged new\n")
    try repo.write("partial.txt", "staged partial\n")
    try repo.git(["add", "tracked.txt", "new.txt", "partial.txt"])
    try repo.write("partial.txt", "staged partial\nunstaged partial\n")
    try FileManager.default.removeItem(at: repo.root.appendingPathComponent("deleted.txt"))
    try repo.git(["add", "deleted.txt"])
    let service = Self.service()

    for file in [
      GitChangedFile(
        path: "tracked.txt", status: .modified, stagedState: .modified, bucket: .staged),
      GitChangedFile(path: "new.txt", status: .added, stagedState: .added, bucket: .staged),
      GitChangedFile(
        path: "deleted.txt", status: .deleted, stagedState: .deleted, bucket: .deleted),
      GitChangedFile(
        path: "partial.txt",
        status: .modified,
        stagedState: .modified,
        unstagedState: .modified,
        bucket: .partiallyStaged
      ),
    ] {
      _ = try await service.unstageFile(
        repoRoot: repo.root.path,
        file: file,
        operationID: GitOperationID("unstage-\(file.path)")
      )
    }

    #expect(try repo.cachedNames().isEmpty)
    #expect(try repo.read("tracked.txt") == "staged tracked\n")
    #expect(try repo.read("new.txt") == "staged new\n")
    #expect(
      FileManager.default.fileExists(atPath: repo.root.appendingPathComponent("deleted.txt").path)
        == false)
    #expect(try repo.read("partial.txt") == "staged partial\nunstaged partial\n")
  }

  @Test
  func stageAndUnstageRenamedRowsDeriveBothOldAndNewPathspecs() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["mv", "tracked.txt", "renamed.txt"])
    try repo.git(["reset", "--", "tracked.txt", "renamed.txt"])
    let service = Self.service()
    let row = GitChangedFile(
      path: "renamed.txt",
      oldPath: "tracked.txt",
      status: .renamed,
      stagedState: .renamed,
      unstagedState: .renamed,
      bucket: .renamed
    )

    _ = try await service.stageFile(
      repoRoot: repo.root.path, file: row, operationID: GitOperationID("stage-rename"))

    #expect(try repo.statusPorcelain().contains("R  tracked.txt -> renamed.txt"))
    #expect(try repo.cachedNames() == ["renamed.txt"])
    #expect(try repo.cachedNames(arguments: ["--diff-filter=D"]) == [])

    _ = try await service.unstageFile(
      repoRoot: repo.root.path, file: row, operationID: GitOperationID("unstage-rename"))

    let status = try repo.statusPorcelain()
    #expect(status.contains(" D tracked.txt"))
    #expect(status.contains("?? renamed.txt"))
    #expect(try repo.cachedNames().isEmpty)
    #expect(try repo.read("renamed.txt") == "initial\n")
  }

  @Test
  func stagingEditsToAStagedRenameStagesOnlyTheNewPath() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.git(["mv", "tracked.txt", "renamed.txt"])
    try repo.write("renamed.txt", "initial\nedited\n")
    let row = GitChangedFile(
      path: "renamed.txt",
      oldPath: "tracked.txt",
      status: .modified,
      stagedState: .renamed,
      unstagedState: .modified,
      bucket: .partiallyStaged
    )

    _ = try await Self.service().stageFile(
      repoRoot: repo.root.path, file: row, operationID: GitOperationID("stage-renamed-edit"))

    #expect(try repo.statusPorcelain() == "R  tracked.txt -> renamed.txt\n")
  }

  @Test
  func unstagingACopyLeavesItsSourceStaged() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("copy.txt", "initial\n")
    try repo.write("tracked.txt", "initial\nsource edit\n")
    try repo.git(["add", "tracked.txt", "copy.txt"])
    let row = GitChangedFile(
      path: "copy.txt",
      oldPath: "tracked.txt",
      status: .copied,
      stagedState: .copied,
      bucket: .renamed
    )

    _ = try await Self.service().unstageFile(
      repoRoot: repo.root.path, file: row, operationID: GitOperationID("unstage-copy"))

    #expect(try repo.cachedNames() == ["tracked.txt"])
  }

  @Test
  func literalPathspecsMutateOnlySelectedWildcardAndMagicRows() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    let selected = ["a*b.txt", "a?b.txt", ":(literal)x"]
    let decoys = ["axb.txt", "acb.txt", "x"]
    for path in selected + decoys {
      try repo.write(path, "\(path)\n")
    }
    let service = Self.service()

    for path in selected {
      _ = try await service.stageFile(
        repoRoot: repo.root.path,
        file: GitChangedFile(
          path: path, status: .untracked, unstagedState: .untracked, bucket: .untracked),
        operationID: GitOperationID("stage-\(path)")
      )
    }

    #expect(try repo.cachedNames() == selected.sorted())
    let status = try repo.statusPorcelain()
    #expect(status.contains("?? axb.txt"))
    #expect(status.contains("?? acb.txt"))
    #expect(status.contains("?? x"))

    for path in selected {
      _ = try await service.unstageFile(
        repoRoot: repo.root.path,
        file: GitChangedFile(path: path, status: .added, stagedState: .added, bucket: .staged),
        operationID: GitOperationID("unstage-\(path)")
      )
    }

    #expect(try repo.cachedNames().isEmpty)
    for path in selected + decoys {
      #expect(try repo.read(path) == "\(path)\n")
    }
  }

  @Test
  func commitCreatesCommitFromExactlyStagedContentAndLeavesUnstagedContentUntouched() async throws {
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write("tracked.txt", "staged content\n")
    try repo.git(["add", "tracked.txt"])
    try repo.write("tracked.txt", "staged content\nunstaged content\n")
    try repo.write("untracked.txt", "not committed\n")
    let service = Self.service()

    let completion = try await service.commit(
      repoRoot: repo.root.path,
      message: "  Commit staged content  ",
      operationID: GitOperationID("commit-staged")
    )

    #expect(completion.refreshDomains == [.branch, .status, .history])
    #expect(try repo.gitString(["log", "-1", "--format=%s"]) == "Commit staged content\n")
    #expect(try repo.gitString(["show", "HEAD:tracked.txt"]) == "staged content\n")
    #expect(try repo.read("tracked.txt") == "staged content\nunstaged content\n")
    #expect(try repo.statusPorcelain().contains(" M tracked.txt"))
    #expect(try repo.statusPorcelain().contains("?? untracked.txt"))
  }

  @Test
  func validationFailuresAreBlockedBeforeGitCommandRunnerIsCalled() async throws {
    let runner = RecordingGitCommandRunner()
    let service = GitRepositoryMutationService(
      commandRunner: runner,
      operationQueue: GitOperationQueue()
    )
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }

    await #expect(throws: GitContractError.self) {
      _ = try await service.commit(
        repoRoot: repo.root.path,
        message: " \n\t ",
        operationID: GitOperationID("empty-message")
      )
    }

    for path in [
      "", "/absolute.txt", "../escape.txt", "nested/../../escape.txt", "nul\u{0}file.txt",
    ] {
      await #expect(throws: GitContractError.self) {
        _ = try await service.stageFile(
          repoRoot: repo.root.path,
          file: GitChangedFile(path: path),
          operationID: GitOperationID("invalid-\(path.hashValue)")
        )
      }
    }

    await #expect(throws: GitContractError.self) {
      _ = try await service.stageFile(
        repoRoot: "relative/repo",
        file: GitChangedFile(path: "tracked.txt"),
        operationID: GitOperationID("relative-root")
      )
    }

    #expect(await runner.requests.isEmpty)
  }

  @Test
  func operationQueuePendingStateAppearsWhileMutationRunsAndClearsAfterSuccessAndFailure()
    async throws
  {
    let gate = MutationAsyncGate()
    let readiness = MutationReadiness()
    let runner = RecordingGitCommandRunner { request in
      await readiness.signal()
      await gate.wait()
      return GitCommandResult(
        stdout: Data(),
        stderr: Data(),
        exitCode: request.arguments.contains("fail.txt") ? 1 : 0,
        commandSummary: GitDiagnosticText.commandSummary(
          repoRoot: request.repoRoot,
          arguments: request.arguments,
          secrets: []
        ),
        stderrPreview: "fatal: mutation failed token=abc123"
      )
    }
    let queue = GitOperationQueue()
    let service = GitRepositoryMutationService(commandRunner: runner, operationQueue: queue)
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }

    async let success = service.stageFile(
      repoRoot: repo.root.path,
      file: GitChangedFile(path: "tracked.txt"),
      operationID: GitOperationID("pending-success")
    )
    do {
      try await readiness.waitUntilReady()
      #expect(await queue.pendingOperations(repoRoot: repo.root.path).count == 1)
      await gate.open()
      _ = try await success
      #expect(await queue.pendingOperations(repoRoot: repo.root.path).isEmpty)
    } catch {
      await gate.open()
      throw error
    }

    do {
      let completion = try await service.stageFile(
        repoRoot: repo.root.path,
        file: GitChangedFile(path: "fail.txt"),
        operationID: GitOperationID("pending-failure")
      )
      guard case .failed(let error) = completion.commandStartedDisposition else {
        Issue.record("Expected stage failure with refresh")
        return
      }
      #expect(completion.refreshDomains == [.status])
      #expect(error.operationFamily == .stage)
      #expect(error.repoRoot == repo.canonicalRoot)
      #expect(error.retrySuitability == .retryable)
      #expect(error.redactedCommandSummary == "git add repo=\(repo.root.lastPathComponent)")
      #expect(error.message.contains("abc123") == false)
      #expect(error.message.contains("fatal: mutation failed"))
    }
    #expect(await queue.pendingOperations(repoRoot: repo.root.path).isEmpty)
  }

  @Test
  func commandArgumentsAndRefreshDomainsAreStable() async throws {
    let runner = RecordingGitCommandRunner()
    let service = GitRepositoryMutationService(
      commandRunner: runner, operationQueue: GitOperationQueue())
    let repo = try MutationTemporaryGitRepository()
    defer { try? repo.remove() }

    _ = try await service.stageFile(
      repoRoot: repo.root.path,
      file: GitChangedFile(
        path: "new.txt", oldPath: "old.txt", status: .renamed, unstagedState: .renamed,
        bucket: .renamed),
      operationID: GitOperationID("record-stage")
    )
    _ = try await service.unstageFile(
      repoRoot: repo.root.path,
      file: GitChangedFile(
        path: "new.txt", oldPath: "old.txt", status: .renamed, stagedState: .renamed,
        bucket: .renamed),
      operationID: GitOperationID("record-unstage")
    )
    _ = try await service.commit(
      repoRoot: repo.root.path,
      message: " message ",
      operationID: GitOperationID("record-commit"),
      requestID: GitRequestID("request")
    )

    let requests = await runner.requests
    #expect(
      requests.map(\.arguments) == [
        ["--literal-pathspecs", "add", "--", "old.txt", "new.txt"],
        ["--literal-pathspecs", "reset", "--", "old.txt", "new.txt"],
        ["commit", "--message", "message"],
      ])
    #expect(
      requests.map(\.repoRoot) == [repo.canonicalRoot, repo.canonicalRoot, repo.canonicalRoot])
    #expect(
      requests.map(\.requestID) == [
        GitRequestID("record-stage"),
        GitRequestID("record-unstage"),
        GitRequestID("request"),
      ])
  }

  @Test
  func parserKeepsMutationBucketInputsDistinguishable() throws {
    let parsed = try Self.parseStatus(
      records: [
        "1 M. N... 100644 100644 100644 h1 h2 staged.txt",
        "1 .M N... 100644 100644 100644 h1 h2 unstaged.txt",
        "? untracked.txt",
        "1 .D N... 100644 100644 000000 h1 h2 deleted.txt",
        "1 M. N... 100644 100644 100644 h1 h2 partial.txt",
        "1 .M N... 100644 100644 100644 h2 h2 partial.txt",
        "2 R. N... 100644 100644 100644 h1 h2 R100 renamed.txt",
        "old.txt",
        "u UU N... 100644 100644 100644 100644 h1 h2 h3 conflicted.txt",
      ]
    )

    #expect(try Self.file("staged.txt", in: parsed).bucket == .staged)
    #expect(try Self.file("unstaged.txt", in: parsed).bucket == .unstaged)
    #expect(try Self.file("untracked.txt", in: parsed).bucket == .untracked)
    #expect(try Self.file("deleted.txt", in: parsed).bucket == .deleted)
    #expect(try Self.file("partial.txt", in: parsed).bucket == .partiallyStaged)
    #expect(try Self.file("renamed.txt", in: parsed).bucket == .renamed)
    #expect(try Self.file("renamed.txt", in: parsed).oldPath == "old.txt")
    #expect(try Self.file("conflicted.txt", in: parsed).bucket == .conflicted)
  }

  private static func service() -> GitRepositoryMutationService {
    GitRepositoryMutationService(
      commandRunner: SynchronousMutationGitCommandRunner(),
      operationQueue: GitOperationQueue()
    )
  }

  private static func parseStatus(records: [String]) throws -> (
    branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot
  ) {
    let data = Data(records.joined(separator: "\0").utf8) + Data([0])
    switch GitStatusParser.parseStatus(data, repoRoot: "/repo") {
    case .success(let parsed):
      return parsed
    case .failure(let error):
      throw error
    }
  }

  private static func file(
    _ path: String,
    in parsed: (branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot)
  ) throws -> GitChangedFile {
    try #require(parsed.workingTree.changedFiles.first { $0.path == path })
  }
}

private struct MutationTemporaryGitRepository {
  let root: URL
  let canonicalRoot: String

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-git-mutation-\(UUID().uuidString)", isDirectory: true)
    canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
    do {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try git(["init"])
      try git(["checkout", "-b", "main"])
      try git(["config", "user.name", "Ibudo Test"])
      try git(["config", "user.email", "ibudo@example.com"])
      try write("tracked.txt", "initial\n")
      try write("deleted.txt", "delete me\n")
      try write("partial.txt", "initial partial\n")
      try git(["add", "tracked.txt", "deleted.txt", "partial.txt"])
      try git(["commit", "-m", "Initial commit"])
    } catch {
      try? remove()
      throw error
    }
  }

  func write(_ path: String, _ body: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(body.utf8).write(to: url)
  }

  func read(_ path: String) throws -> String {
    let data = try Data(contentsOf: root.appendingPathComponent(path))
    return String(data: data, encoding: .utf8) ?? ""
  }

  func statusPorcelain() throws -> String {
    try gitString(["status", "--porcelain"])
  }

  func cachedNames(arguments: [String] = []) throws -> [String] {
    try gitString(["diff", "--cached", "--name-only"] + arguments)
      .split(separator: "\n")
      .map(String.init)
      .sorted()
  }

  func git(_ arguments: [String]) throws {
    _ = try gitOutput(arguments)
  }

  func gitString(_ arguments: [String]) throws -> String {
    String(data: try gitOutput(arguments), encoding: .utf8) ?? ""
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
    let message =
      String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    throw MutationGitTestFailure(description: message)
  }

  func remove() throws {
    try FileManager.default.removeItem(at: root)
  }
}

private struct MutationGitTestFailure: Error, CustomStringConvertible {
  let description: String
}

private actor RecordingGitCommandRunner: GitCommandRunning {
  typealias Handler = @Sendable (GitCommandRequest) async -> GitCommandResult

  private(set) var requests: [GitCommandRequest] = []
  private let handler: Handler

  init(
    handler: @escaping Handler = { request in
      GitCommandResult(
        stdout: Data(),
        stderr: Data(),
        exitCode: 0,
        commandSummary: GitDiagnosticText.commandSummary(
          repoRoot: request.repoRoot, arguments: request.arguments, secrets: [])
      )
    }
  ) {
    self.handler = handler
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    requests.append(request)
    return await handler(request)
  }
}

private struct SynchronousMutationGitCommandRunner: GitCommandRunning {
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "-C", request.repoRoot] + request.arguments
    process.environment = Self.environment(overrides: request.environmentOverrides)
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr

    do {
      try process.run()
    } catch {
      return GitCommandResult(
        stdout: Data(),
        stderr: Data("git process failed to start".utf8),
        exitCode: 127,
        commandSummary: Self.commandSummary(for: request),
        stderrPreview: "git process failed to start"
      )
    }

    process.waitUntilExit()
    let stdoutData = stdout.fileHandleForReading.readDataToEndOfFile()
    let stderrData = stderr.fileHandleForReading.readDataToEndOfFile()
    let boundedStdout = Self.bound(stdoutData, limit: request.stdoutLimit)
    let boundedStderr = Self.bound(stderrData, limit: request.stderrLimit)

    return GitCommandResult(
      stdout: boundedStdout.data,
      stderr: boundedStderr.data,
      exitCode: process.terminationStatus,
      commandSummary: Self.commandSummary(for: request),
      stdoutTruncated: boundedStdout.truncated,
      stderrTruncated: boundedStderr.truncated,
      stdoutPreview: Self.preview(boundedStdout.data),
      stderrPreview: Self.preview(boundedStderr.data)
    )
  }

  private static func environment(overrides: [String: String]) -> [String: String] {
    var environment = ProcessInfo.processInfo.environment
    environment.merge(overrides) { _, override in override }
    environment["GIT_TERMINAL_PROMPT"] = "0"
    environment["GIT_OPTIONAL_LOCKS"] = "0"
    environment["GIT_PAGER"] = "cat"
    environment["PAGER"] = "cat"
    environment["NO_COLOR"] = "1"
    environment.removeValue(forKey: "GIT_EXTERNAL_DIFF")
    return environment
  }

  private static func commandSummary(for request: GitCommandRequest) -> String {
    GitDiagnosticText.commandSummary(
      repoRoot: request.repoRoot, arguments: request.arguments, secrets: [])
  }

  private static func preview(_ data: Data) -> String {
    GitDiagnosticText.commandPreview(String(data: data, encoding: .utf8) ?? "")
  }

  private static func bound(_ data: Data, limit: Int) -> (data: Data, truncated: Bool) {
    guard data.count > limit else {
      return (data, false)
    }
    return (Data(data.prefix(limit)), true)
  }
}

private actor MutationAsyncGate {
  private var isOpen = false
  private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

  func wait() async {
    if isOpen || Task.isCancelled { return }
    let id = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if isOpen || Task.isCancelled {
          continuation.resume()
        } else {
          waiters[id] = continuation
        }
      }
    } onCancel: {
      Task { await self.cancelWaiter(id: id) }
    }
  }

  func open() {
    isOpen = true
    let continuations = waiters.values
    waiters.removeAll()
    for continuation in continuations {
      continuation.resume()
    }
  }

  private func cancelWaiter(id: UUID) {
    waiters.removeValue(forKey: id)?.resume()
  }
}

private actor MutationReadiness {
  private var isReady = false
  private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

  func signal() {
    guard !isReady else { return }
    isReady = true
    let continuations = waiters.values
    waiters.removeAll()
    for continuation in continuations {
      continuation.resume()
    }
  }

  func waitUntilReady(timeout: Duration = .seconds(10)) async throws {
    if isReady { return }
    let id = UUID()
    try await withCheckedThrowingContinuation { continuation in
      waiters[id] = continuation
      Task {
        try? await Task.sleep(for: timeout)
        failWaiter(id: id)
      }
    }
  }

  private func failWaiter(id: UUID) {
    waiters.removeValue(forKey: id)?.resume(
      throwing: MutationReadinessTimeoutError()
    )
  }
}

private struct MutationReadinessTimeoutError: Error, CustomStringConvertible {
  var description: String {
    "Timed out waiting for the mutation command runner to start."
  }
}
