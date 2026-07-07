import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRepositoryResolverSwiftPMTests")
struct GitRepositoryResolverSwiftPMTests {
  @Test
  func relativePathsAreRejectedBeforeRunningGit() async {
    let runner = RecordingGitCommandRunner()
    let resolver = GitRepositoryResolver(commandRunner: runner)

    let result = await resolver.resolve(path: "relative/project", requestID: GitRequestID("relative"))

    #expect(result.unavailableReason == .pathNotAbsolute)
    #expect(result.error?.code == .pathNotAbsolute)
    #expect(await runner.requests.isEmpty)
  }

  @Test(arguments: [
    "git@github.com:owner/repo.git",
    "ssh://git@github.com/owner/repo.git",
    "user@example.com:owner/repo.git",
    "github.com:owner/repo.git",
  ])
  func remoteLikePathsAreReportedAsRemoteGitUnavailable(path: String) async {
    let runner = RecordingGitCommandRunner()
    let resolver = GitRepositoryResolver(commandRunner: runner)

    let result = await resolver.resolve(path: path, requestID: GitRequestID("remote"))

    #expect(result.unavailableReason == .remoteGitUnavailable)
    #expect(result.error?.code == .remoteGitUnavailable)
    #expect(await runner.requests.isEmpty)
  }

  @Test
  func missingAbsolutePathsReturnStructuredPathErrorsWithoutRunningGit() async {
    let runner = RecordingGitCommandRunner()
    let resolver = GitRepositoryResolver(commandRunner: runner)
    let path = Self.uniqueMissingPath()

    let result = await resolver.resolve(path: path, requestID: GitRequestID("missing"))

    #expect(result.unavailableReason == .pathMissing)
    #expect(result.error?.code == .pathMissing)
    #expect(result.error?.originalPath == path)
    #expect(await runner.requests.isEmpty)
  }

  @Test
  func nonRepoDirectoriesReturnNotARepositoryAvailability() async throws {
    let directory = try TemporaryDirectory()
    defer { try? directory.remove() }
    let resolver = GitRepositoryResolver()

    let result = await resolver.resolve(path: directory.url.path, requestID: GitRequestID("non-repo"))

    #expect(result.unavailableReason == .notARepository)
    #expect(result.error?.code == .notARepository)
  }

  @Test
  func filesystemRootPathReturnsStructuredUnavailableStateWhenItIsNotARepository() async {
    let resolver = GitRepositoryResolver()

    let result = await resolver.resolve(path: "/", requestID: GitRequestID("root"))

    #expect(result.unavailableReason == .notARepository)
    #expect(result.error?.code == .notARepository)
  }

  @Test
  func initializedRepositoryResolvesCanonicalRootFromRootSubdirectoryAndFile() async throws {
    let repo = try TemporaryGitRepository()
    defer { try? repo.remove() }
    let resolver = GitRepositoryResolver()

    let rootResult = await resolver.resolve(path: repo.root.path, requestID: GitRequestID("root"))
    let subdirectoryResult = await resolver.resolve(
      path: repo.subdirectory.path,
      requestID: GitRequestID("subdirectory")
    )
    let fileResult = await resolver.resolve(path: repo.file.path, requestID: GitRequestID("file"))

    #expect(rootResult.repositoryID == GitRepositoryID(root: repo.canonicalRoot))
    #expect(subdirectoryResult.repositoryID == GitRepositoryID(root: repo.canonicalRoot))
    #expect(fileResult.repositoryID == GitRepositoryID(root: repo.canonicalRoot))
    #expect(rootResult.repoRoot == repo.canonicalRoot)
    #expect(subdirectoryResult.repoRoot == repo.canonicalRoot)
    #expect(fileResult.repoRoot == repo.canonicalRoot)
    #expect(rootResult.originalPath == repo.root.path)
    #expect(subdirectoryResult.originalPath == repo.subdirectory.path)
    #expect(fileResult.originalPath == repo.file.path)
    #expect(rootResult.pathKind == .repositoryRoot)
    #expect(subdirectoryResult.pathKind == .directory)
    #expect(fileResult.pathKind == .file)
  }

  @Test
  func resolverUsesFileParentDirectoryAsCandidateDirectory() async throws {
    let repo = try TemporaryGitRepository()
    defer { try? repo.remove() }
    let runner = RecordingGitCommandRunner(
      result: .succeeded(stdout: repo.canonicalRoot.data(using: .utf8)!, stderr: Data())
    )
    let resolver = GitRepositoryResolver(commandRunner: runner)

    _ = await resolver.resolve(path: repo.file.path, requestID: GitRequestID("file-parent"))

    let requests = await runner.requests
    #expect(requests.map(\.repoRoot) == [repo.file.deletingLastPathComponent().path])
    #expect(requests.first?.arguments == [
      "rev-parse", "--path-format=absolute", "--show-toplevel",
    ])
  }

  @Test
  func commandRunnerForcesMachineReadableGitEnvironmentAndRedactsDiagnostics() async {
    let executor = RecordingGitProcessExecutor(
      result: GitProcessExecutionResult(
        stdout: Data("ok".utf8),
        stderr: Data("secret-token-value".utf8),
        exitCode: 42,
        timedOut: false,
        stdoutTruncated: true,
        stderrTruncated: true
      )
    )
    let runner = GitProcessCommandRunner(processExecutor: executor)
    let result = await runner.run(
      GitCommandRequest(
        repoRoot: "/repo",
        arguments: ["status"],
        environmentOverrides: [
          "GIT_DIR": "/hostile/git-dir",
          "GIT_WORK_TREE": "/hostile/work-tree",
          "GIT_INDEX_FILE": "/hostile/index",
          "GIT_COMMON_DIR": "/hostile/common",
          "GIT_OBJECT_DIRECTORY": "/hostile/objects",
          "GIT_ALTERNATE_OBJECT_DIRECTORIES": "/hostile/alternate",
          "GIT_CEILING_DIRECTORIES": "/hostile/ceiling",
          "SECRET_TOKEN": "secret-token-value",
        ],
        timeout: 2,
        requestID: GitRequestID("env")
      )
    )

    let invocations = await executor.invocations
    #expect(invocations.count == 1)
    #expect(invocations.first?.arguments == [
      "-C", "/repo", "-c", "color.ui=false", "-c", "core.pager=cat", "-c",
      "diff.external=", "status",
    ])
    #expect(invocations.first?.environment["GIT_TERMINAL_PROMPT"] == "0")
    #expect(invocations.first?.environment["GIT_OPTIONAL_LOCKS"] == "0")
    #expect(invocations.first?.environment["GIT_PAGER"] == "cat")
    #expect(invocations.first?.environment["PAGER"] == "cat")
    #expect(invocations.first?.environment["NO_COLOR"] == "1")
    #expect(invocations.first?.environment["GIT_EXTERNAL_DIFF"] == nil)
    #expect(invocations.first?.environment["GIT_DIR"] == nil)
    #expect(invocations.first?.environment["GIT_WORK_TREE"] == nil)
    #expect(invocations.first?.environment["GIT_INDEX_FILE"] == nil)
    #expect(invocations.first?.environment["GIT_COMMON_DIR"] == nil)
    #expect(invocations.first?.environment["GIT_OBJECT_DIRECTORY"] == nil)
    #expect(invocations.first?.environment["GIT_ALTERNATE_OBJECT_DIRECTORIES"] == nil)
    #expect(invocations.first?.environment["GIT_CEILING_DIRECTORIES"] == nil)
    #expect(invocations.first?.environment["SECRET_TOKEN"] == "secret-token-value")
    #expect(result.exitCode == 42)
    #expect(result.stdoutTruncated)
    #expect(result.stderrTruncated)
    #expect(result.commandSummary.contains("secret-token-value") == false)
    #expect(result.stderrPreview.contains("secret-token-value") == false)
  }

  @Test
  func unrelatedExit128MapsToRepositoryUnavailable() async throws {
    let directory = try TemporaryDirectory()
    defer { try? directory.remove() }
    let resolver = GitRepositoryResolver(
      commandRunner: RecordingGitCommandRunner(
        result: .failed(exitCode: 128, stdout: Data(), stderr: Data("fatal: ambiguous argument".utf8))
      )
    )

    let result = await resolver.resolve(path: directory.url.path, requestID: GitRequestID("128"))

    #expect(result.unavailableReason == .repoUnavailable)
    #expect(result.error?.code == .repoUnavailable)
  }

  @Test
  func foundationExecutorDrainsOutputWhileRunningAndReportsTruncation() async {
    let executor = GitFoundationProcessExecutor()
    let script = "yes o | head -c 200000; yes e | head -c 200000 1>&2"

    let result = await executor.run(
      GitProcessInvocation(
        executableURL: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", script],
        environment: ProcessInfo.processInfo.environment,
        timeout: 5,
        terminationGraceInterval: 0.2,
        stdoutLimit: 128,
        stderrLimit: 64
      )
    )

    #expect(result.exitCode == 0)
    #expect(result.stdout.count == 128)
    #expect(result.stderr.count == 64)
    #expect(result.stdoutTruncated)
    #expect(result.stderrTruncated)
  }

  @Test
  func foundationExecutorKillsProcessThatIgnoresTerminateAfterTimeout() async {
    let executor = GitFoundationProcessExecutor()
    let startedAt = Date()

    let result = await executor.run(
      GitProcessInvocation(
        executableURL: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "trap '' TERM; while true; do sleep 1; done"],
        environment: ProcessInfo.processInfo.environment,
        timeout: 0.1,
        terminationGraceInterval: 0.1,
        stdoutLimit: 128,
        stderrLimit: 128
      )
    )

    #expect(result.timedOut)
    #expect(Date().timeIntervalSince(startedAt) < 2)
  }

  @Test
  func foundationExecutorPreservesCancellationWhenTerminateExitsPromptly() async throws {
    let executor = GitFoundationProcessExecutor()
    let task = Task {
      await executor.run(
        GitProcessInvocation(
          executableURL: URL(fileURLWithPath: "/bin/sh"),
          arguments: ["-c", "while true; do sleep 1; done"],
          environment: ProcessInfo.processInfo.environment,
          timeout: 10,
          terminationGraceInterval: 0.5,
          stdoutLimit: 128,
          stderrLimit: 128
        )
      )
    }

    try await Task.sleep(nanoseconds: 100_000_000)
    task.cancel()
    let result = await task.value

    #expect(result.cancelled)
    #expect(result.timedOut == false)
  }

  @Test
  func commandRunnerScrubsGitCeilingDirectoriesBeforeRepositoryDiscovery() async throws {
    let repo = try TemporaryGitRepository()
    defer { try? repo.remove() }
    let runner = GitProcessCommandRunner()

    let result = await runner.run(
      GitCommandRequest(
        repoRoot: repo.subdirectory.path,
        arguments: ["rev-parse", "--path-format=absolute", "--show-toplevel"],
        environmentOverrides: ["GIT_CEILING_DIRECTORIES": repo.root.path],
        timeout: 3,
        requestID: GitRequestID("ceiling")
      )
    )

    #expect(result.succeeded)
    let resolvedRoot = String(data: result.stdout, encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(resolvedRoot.map(Self.canonicalPath) == repo.canonicalRoot)
  }

  @Test
  func commandResultConvenienceFactoriesBoundDiagnosticPreviews() {
    let secret = "secret-token-value"
    let oversized = Data(String(repeating: "x", count: 700).appending(secret).utf8)

    let result = GitCommandResult.failed(
      exitCode: 1,
      stdout: oversized,
      stderr: oversized,
      redactedSecrets: [secret]
    )

    #expect(result.stdout == oversized)
    #expect(result.stderr == oversized)
    #expect(result.stdoutPreview.count <= GitCommandResult.maxPreviewLength)
    #expect(result.stderrPreview.count <= GitCommandResult.maxPreviewLength)
    #expect(result.stdoutPreview.contains(secret) == false)
    #expect(result.stderrPreview.contains(secret) == false)
  }

  private static func uniqueMissingPath() -> String {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-missing-\(UUID().uuidString)")
      .path
  }

  private static func canonicalPath(_ path: String) -> String {
    URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
  }
}

private actor RecordingGitCommandRunner: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []
  private let result: GitCommandResult

  init(result: GitCommandResult = .failed(exitCode: 128, stdout: Data(), stderr: Data())) {
    self.result = result
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    requests.append(request)
    return result
  }
}

private actor RecordingGitProcessExecutor: GitProcessExecuting {
  private(set) var invocations: [GitProcessInvocation] = []
  private let result: GitProcessExecutionResult

  init(result: GitProcessExecutionResult) {
    self.result = result
  }

  func run(_ invocation: GitProcessInvocation) async -> GitProcessExecutionResult {
    invocations.append(invocation)
    return result
  }
}

private struct TemporaryDirectory {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-git-resolver-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  func remove() throws {
    try FileManager.default.removeItem(at: url)
  }
}

private struct TemporaryGitRepository {
  let root: URL
  let subdirectory: URL
  let file: URL
  let canonicalRoot: String

  init() throws {
    let directory = try TemporaryDirectory()
    root = directory.url
    do {
      subdirectory = root.appendingPathComponent("Sources", isDirectory: true)
      file = subdirectory.appendingPathComponent("App.swift")
      try FileManager.default.createDirectory(at: subdirectory, withIntermediateDirectories: true)
      try Data("print(\"hello\")\n".utf8).write(to: file)
      try Self.git(["init"], at: root)
      try Self.git(["config", "user.name", "Ibudo Test"], at: root)
      try Self.git(["config", "user.email", "ibudo@example.com"], at: root)
      try Self.git(["add", "."], at: root)
      try Self.git(["commit", "-m", "Initial commit"], at: root)
      canonicalRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
    } catch {
      try? directory.remove()
      throw error
    }
  }

  func remove() throws {
    try FileManager.default.removeItem(at: root)
  }

  private static func git(_ arguments: [String], at directory: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["git", "-C", directory.path] + arguments
    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()
    if process.terminationStatus != 0 {
      let message = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        ?? ""
      throw GitTestFailure(message)
    }
  }
}

private struct GitTestFailure: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}
