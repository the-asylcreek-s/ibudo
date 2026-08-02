import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitCommandRunnerSwiftPMTests")
struct GitCommandRunnerSwiftPMTests {
  @Test
  func existingGitInvocationStillInheritsInputAndUsesNoProcessDirectory() async {
    let executor = GitRunnerRecordingExecutor()
    let runner = GitProcessCommandRunner(processExecutor: executor)

    _ = await runner.run(GitCommandRequest(
      repoRoot: "/repo", arguments: ["status"], timeout: 2,
      requestID: GitRequestID("unchanged")))

    let invocation = await executor.invocations.first
    #expect(invocation?.executableDisplayName == "git")
    #expect(invocation?.currentDirectoryURL == nil)
    #expect(invocation?.standardInput == .inherit)
    #expect(invocation?.arguments == [
      "-C", "/repo", "-c", "color.ui=false", "-c", "core.pager=cat", "-c",
      "diff.external=", "status",
    ])
  }

  @Test
  func explicitInputDoesNotBlockTheProcessTimeout() async {
    let executor = GitFoundationProcessExecutor()
    let clock = ContinuousClock()
    let start = clock.now

    let result = await executor.run(GitProcessInvocation(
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
