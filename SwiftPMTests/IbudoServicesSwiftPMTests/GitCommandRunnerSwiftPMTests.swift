import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("GitCommandRunnerSwiftPMTests")
struct GitCommandRunnerSwiftPMTests {
  @Test
  func restrictsSupportedReadFormsAndPreservesMutationInvocations() async {
    let reads = [
      ["remote"], ["remote", "-v"], ["remote", "get-url", "origin"],
      ["remote", "get-url", "--", "origin"], ["ls-remote", "--get-url", "--", "origin"],
      ["check-attr", "-z", "conflict-marker-size", "--", "file"],
      ["stash", "list"], ["stash", "show", "-p"], ["--literal-pathspecs", "status"],
      ["symbolic-ref", "-q", "HEAD"], ["config", "--get", "branch.main.remote"],
      ["hash-object", "--no-filters", "--", "-w"],
    ]
    let unrestricted = [
      ["commit"], ["--literal-pathspecs", "add", "--", "file"], ["checkout", "main"],
      ["fetch"], ["push"], ["remote", "add", "origin", "url"], ["remote", "-v", "add", "origin", "url"],
      ["remote", "get-url"], ["remote", "get-url", "origin", "extra"],
      ["stash", "push"], ["stash", "pop"], ["stash", "apply"], ["stash", "drop"],
      ["ls-remote", "--", "origin", "HEAD"], ["symbolic-ref", "HEAD", "refs/heads/main"],
      ["config", "core.bare", "true"], ["hash-object", "-w", "--stdin"],
    ]
    let executor = GitRunnerRecordingExecutor()
    let runner = GitProcessCommandRunner(processExecutor: executor)
    for (commands, allowsChildProcesses) in [(reads, false), (unrestricted, true)] {
      for arguments in commands {
        _ = await runner.run(GitCommandRequest(
          repoRoot: "/repo", arguments: arguments, timeout: 2,
          requestID: GitRequestID("classification")))
        #expect(await executor.invocations.last?.allowsChildProcesses == allowsChildProcesses, "\(arguments)")
      }
    }
  }

  @Test
  func concurrentProcessesDrainTheirOutputBeforeReturning() async {
    let executor = GitFoundationProcessExecutor()
    await withTaskGroup(of: GitProcessExecutionResult.self) { group in
      for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount * 2) {
        group.addTask {
          await executor.run(
            GitProcessInvocation(
              executableURL: URL(fileURLWithPath: "/bin/echo"),
              arguments: ["complete"], environment: [:], timeout: 2,
              stdoutLimit: 1_024, stderrLimit: 1_024))
        }
      }
      for await result in group {
        #expect(result.exitCode == 0)
        #expect(!result.timedOut)
        #expect(result.stdout == Data("complete\n".utf8))
      }
    }
  }

  @Test
  func existingGitInvocationStillInheritsInputAndUsesNoProcessDirectory() async {
    let executor = GitRunnerRecordingExecutor()
    let runner = GitProcessCommandRunner(processExecutor: executor)

    _ = await runner.run(
      GitCommandRequest(
        repoRoot: "/repo", arguments: ["status"], timeout: 2,
        requestID: GitRequestID("unchanged")))

    let invocation = await executor.invocations.last
    #expect(invocation?.executableDisplayName == "git")
    #expect(invocation?.currentDirectoryURL == nil)
    #expect(invocation?.standardInput == .inherit)
    #expect(invocation?.allowsChildProcesses == false)
    #expect(invocation?.arguments.suffix(2) == ["status", "--ignore-submodules=dirty"])
  }

  @Test
  func remoteRequestClosesInputAndPreservesCredentialEnvironment() async {
    let executor = GitRunnerRecordingExecutor()
    let runner = GitProcessCommandRunner(processExecutor: executor)

    _ = await runner.run(
      GitCommandRequest(
        repoRoot: "/repo", arguments: ["fetch", "--", "upstream"],
        environmentOverrides: [
          "GIT_ASKPASS": "/usr/local/bin/askpass",
          "GIT_CONFIG_COUNT": "1",
          "GIT_CONFIG_KEY_0": "credential.helper",
          "GIT_CONFIG_VALUE_0": "keychain",
        ],
        standardInput: .closed,
        timeout: 120, requestID: GitRequestID("remote")))

    let invocation = await executor.invocations.first
    #expect(invocation?.standardInput == .closed)
    #expect(invocation?.allowsChildProcesses == true)
    #expect(invocation?.environment["GIT_TERMINAL_PROMPT"] == "0")
    #expect(invocation?.environment["GIT_ASKPASS"] == "/usr/local/bin/askpass")
    #expect(invocation?.environment["GIT_CONFIG_KEY_0"] == "credential.helper")
    #expect(invocation?.environment["GIT_CONFIG_VALUE_0"] == "keychain")
  }

  @Test
  func sidebarRefreshAndPatchRunWithoutRepositoryCommands() async throws {
    let repo = try RefreshTemporaryGitRepository()
    defer { try? repo.remove() }
    try repo.write(".gitattributes", "tracked.txt filter=fixture=read diff=fixture\n")
    try repo.git(["config", "filter.fixture=read.clean", "/usr/bin/tee .clean-marker"])
    try repo.git(["config", "filter.fixture=read.required", "true"])
    try repo.git(["config", "diff.fixture.textconv", "/usr/bin/touch .textconv-marker"])
    try repo.write("tracked.txt", "updated content\n")

    let outcome = await GitRepositoryRefreshService(repositoryStore: GitRepositoryStore())
      .refresh(repoRoot: repo.root.path)
    let snapshot = try #require(outcome.snapshot)
    let request = GitWorkingTreeDiffRequest(
      repoRoot: repo.root.path, paneContentID: "sidebar",
      requestID: GitRequestID("filtered-sidebar"), documentID: "sidebar", generation: 1,
      workingTree: snapshot.workingTree,
      statusIdentity: GitWorkingTreeStatusIdentity("status"))
    let path = try #require(RepositoryRelativePath(rawValue: "tracked.txt"))
    let patch = try await GitWorkingTreeDiffService().acquireSidebarFile(request, path: path, lane: .unstaged)

    #expect(patch.stats.additions == 1)
    #expect(patch.stats.deletions == 1)
    #expect(!FileManager.default.fileExists(atPath: repo.root.appendingPathComponent(".clean-marker").path))
    #expect(!FileManager.default.fileExists(atPath: repo.root.appendingPathComponent(".textconv-marker").path))
  }

  @Test
  func explicitInputDoesNotBlockTheProcessTimeout() async {
    let executor = GitFoundationProcessExecutor()
    let clock = ContinuousClock()
    let start = clock.now

    let result = await executor.run(
      GitProcessInvocation(
        executableURL: URL(fileURLWithPath: "/usr/bin/tail"),
        arguments: ["-f", "/dev/null"], environment: [:],
        standardInput: .data(Data(repeating: 65, count: 1_048_576)), timeout: 0.05,
        terminationGraceInterval: 0.05, stdoutLimit: 16, stderrLimit: 16))

    #expect(clock.now - start < .seconds(1))
    #expect(result.timedOut)
  }
}

private actor GitRunnerRecordingExecutor: GitProcessExecuting {
  private(set) var invocations: [GitProcessInvocation] = []

  func run(_ invocation: GitProcessInvocation) async -> GitProcessExecutionResult {
    invocations.append(invocation)
    return GitProcessExecutionResult(
      stdout: Data(), stderr: Data(), exitCode: 0, timedOut: false)
  }

  @Test
  func launcherGitFollowsRequestDeveloperDirectory() throws {
    let selected = Process()
    let output = Pipe()
    selected.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
    selected.arguments = ["-p"]
    selected.standardOutput = output
    try selected.run()
    selected.waitUntilExit()
    let developer = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    func invocation(_ developerDirectory: String) -> GitProcessInvocation {
      GitProcessInvocation(
        executableURL: URL(fileURLWithPath: "/usr/bin/git"), executableDisplayName: "git",
        arguments: [], environment: ["DEVELOPER_DIR": developerDirectory], timeout: 3,
        stdoutLimit: 1_024, stderrLimit: 1_024)
    }

    #expect(
      GitFoundationProcessExecutor.launcherGitURL(for: invocation(developer))?.path
        == URL(fileURLWithPath: developer).appendingPathComponent("usr/bin/git").path)
    #expect(GitFoundationProcessExecutor.launcherGitURL(for: invocation("/var/empty")) == nil)
  }

}
