import Foundation
import IbudoServices
import Testing

@Suite("GitHubCommandRunnerSwiftPMTests")
struct GitHubCommandRunnerSwiftPMTests {
  @Test
  func runnerUsesExactDirectoryClosedInputBoundedOutputAndNonInteractiveEnvironment() async {
    let executor = RecordingGitHubProcessExecutor(.init(
      stdout: Data(repeating: 65, count: 12), stderr: Data(repeating: 66, count: 12),
      exitCode: 0, timedOut: false))
    let runner = GitHubProcessCommandRunner(
      processExecutor: executor, executableURL: URL(fileURLWithPath: "/opt/bin/gh"),
      environmentResolver: GitHubTestEnvironment())

    let result = await runner.run(.init(
      currentDirectory: "/repo", arguments: ["repo", "view"], timeout: 2,
      stdoutLimit: 8, stderrLimit: 7))

    let invocation = await executor.invocations.first
    #expect(invocation?.executableURL.path == "/opt/bin/gh")
    #expect(invocation?.currentDirectoryURL?.path == "/repo")
    #expect(invocation?.standardInput == .closed)
    #expect(invocation?.environment["GH_PROMPT_DISABLED"] == "1")
    #expect(invocation?.environment["GH_PAGER"] == "cat")
    #expect(invocation?.environment["GH_NO_UPDATE_NOTIFIER"] == "1")
    #expect(invocation?.environment["GH_REPO"] == nil)
    #expect(result.stdout.count == 8)
    #expect(result.stderr.count == 7)
    #expect(result.stdoutTruncated && result.stderrTruncated)
    #expect(result.commandSummary == "gh")
  }

  @Test
  func runnerPassesExplicitInputWithoutLeakingItIntoDiagnostics() async {
    let executor = RecordingGitHubProcessExecutor(.init(
      stdout: Data(), stderr: Data("private-json".utf8), exitCode: 1, timedOut: false))
    let runner = GitHubProcessCommandRunner(
      processExecutor: executor, executableURL: URL(fileURLWithPath: "/usr/bin/true"),
      environmentResolver: GitHubTestEnvironment())

    let result = await runner.run(.init(
      currentDirectory: "/repo", arguments: ["pr", "create", "private-title"],
      standardInput: Data("private-body".utf8), timeout: 2))

    #expect(await executor.invocations.first?.standardInput == .data(Data("private-body".utf8)))
    #expect(result.commandSummary == "gh")
    #expect(result.stderrPreview.contains("private-json") == false)
    #expect(result.stderrPreview.contains("private-body") == false)
    #expect(result.stderrPreview.contains("private-title") == false)
  }

  @Test
  func runnerPreservesTimeoutCancellationAndMissingExecutableClassification() async {
    let runner = GitHubProcessCommandRunner(
      processExecutor: RecordingGitHubProcessExecutor(.init(
        stdout: Data(), stderr: Data(), exitCode: 127, timedOut: true, cancelled: true,
        didStart: false)),
      executableURL: URL(fileURLWithPath: "/missing/gh"),
      environmentResolver: GitHubTestEnvironment())

    let result = await runner.run(.init(currentDirectory: "/repo", arguments: [], timeout: 1))

    #expect(result.timedOut)
    #expect(result.cancelled)
    #expect(!result.didStart)
    #expect(result.startFailure == .executableMissing)
  }

  @Test
  func runnerClassifiesLaunchFailureSeparatelyFromMissingExecutable() async {
    let runner = GitHubProcessCommandRunner(
      processExecutor: RecordingGitHubProcessExecutor(.init(
        stdout: Data(), stderr: Data(), exitCode: 127, timedOut: false, didStart: false)),
      executableURL: URL(fileURLWithPath: "/usr/bin/true"),
      environmentResolver: GitHubTestEnvironment())

    let result = await runner.run(.init(currentDirectory: "/missing-directory", arguments: [], timeout: 1))

    #expect(!result.didStart)
    #expect(result.startFailure == .launchFailed)
  }

  @Test
  func runnerFindsExecutableThroughResolvedRepositoryPath() async throws {
    let homeDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let executable = homeDirectory.appendingPathComponent(".nix-profile/bin/gh")
    try FileManager.default.createDirectory(
      at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\n".utf8).write(to: executable)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: executable.path)
    defer { try? FileManager.default.removeItem(at: homeDirectory) }
    let executor = RecordingGitHubProcessExecutor(.init(
      stdout: Data(), stderr: Data(), exitCode: 0, timedOut: false))
    let runner = GitHubProcessCommandRunner(
      processExecutor: executor,
      environmentResolver: GitHubTestEnvironment(values: ["PATH": executable.deletingLastPathComponent().path]))

    _ = await runner.run(.init(currentDirectory: "/repo", arguments: [], timeout: 1))

    #expect(await executor.invocations.first?.executableURL == executable)
  }
}
