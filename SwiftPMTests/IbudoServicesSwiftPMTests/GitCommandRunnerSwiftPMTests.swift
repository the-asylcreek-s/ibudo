import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitCommandRunnerSwiftPMTests")
struct GitCommandRunnerSwiftPMTests {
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

    let invocation = await executor.invocations.first
    #expect(invocation?.executableDisplayName == "git")
    #expect(invocation?.currentDirectoryURL == nil)
    #expect(invocation?.standardInput == .inherit)
    #expect(
      invocation?.arguments == [
        "-C", "/repo", "-c", "color.ui=false", "-c", "core.pager=cat", "-c",
        "diff.external=", "-c", "core.fsmonitor=false", "-c", "safe.bareRepository=explicit", "status",
      ])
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
    #expect(invocation?.environment["GIT_TERMINAL_PROMPT"] == "0")
    #expect(invocation?.environment["GIT_ASKPASS"] == "/usr/local/bin/askpass")
    #expect(invocation?.environment["GIT_CONFIG_KEY_0"] == "credential.helper")
    #expect(invocation?.environment["GIT_CONFIG_VALUE_0"] == "keychain")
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
}
