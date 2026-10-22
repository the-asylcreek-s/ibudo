import Foundation
import IbudoServices
import Testing

struct GitHubTestEnvironment: RepositoryEnvironmentResolving {
  var values: [String: String] = ["PATH": "/usr/bin:/bin", "HOME": "/test-home"]
  func resolve(root: String) async throws -> [String: String] { values }
}

@Suite("GitHubEnvironmentScopeSwiftPMTests")
struct GitHubEnvironmentScopeSwiftPMTests {
  @Test func snapshotIsSharedWithinWorkflowAndFreshOnNextWorkflow() async throws {
    let resolver = CountingRepositoryEnvironment()
    let executor = RecordingGitHubProcessExecutor(.init(
      stdout: Data(), stderr: Data(), exitCode: 0, timedOut: false))
    let runner = GitHubProcessCommandRunner(
      processExecutor: executor, executableURL: URL(fileURLWithPath: "/usr/bin/true"),
      environmentResolver: resolver)
    let request = GitHubCommandRequest(currentDirectory: "/", arguments: ["api"], timeout: 1)
    await GitHubEnvironmentScope.withRoot("/repo-a") {
      async let first = runner.run(request)
      async let second = runner.run(request)
      _ = await (first, second)
    }
    #expect(await resolver.calls == ["/repo-a"])
    await GitHubEnvironmentScope.withRoot("/repo-a") { _ = await runner.run(request) }
    #expect(await resolver.calls == ["/repo-a", "/repo-a"])
    #expect(await executor.invocations.map(\.currentDirectoryURL?.path) == ["/repo-a", "/repo-a", "/repo-a"])
  }

  @Test func simultaneousRepositoriesNeverShareCredentials() async {
    let resolver = CountingRepositoryEnvironment()
    let executor = RecordingGitHubProcessExecutor(.init(
      stdout: Data(), stderr: Data(), exitCode: 0, timedOut: false))
    let runner = GitHubProcessCommandRunner(
      processExecutor: executor, executableURL: URL(fileURLWithPath: "/usr/bin/true"),
      environmentResolver: resolver)
    await withTaskGroup(of: Void.self) { group in
      for root in ["/repo-a", "/repo-b"] {
        group.addTask {
          await GitHubEnvironmentScope.withRoot(root) {
            _ = await runner.run(.init(currentDirectory: "/", arguments: [], timeout: 1))
          }
        }
      }
    }
    let invocations = await executor.invocations
    #expect(invocations.count == 2)
    for invocation in invocations {
      #expect(invocation.environment["GH_TOKEN"] == invocation.currentDirectoryURL?.path)
    }
  }

  @Test func storedLoginConfigurationSurvivesWithoutTokenAndDebugIsDisabled() async {
    let executor = RecordingGitHubProcessExecutor(.init(
      stdout: Data(), stderr: Data(), exitCode: 0, timedOut: false))
    let runner = GitHubProcessCommandRunner(
      processExecutor: executor, executableURL: URL(fileURLWithPath: "/usr/bin/true"),
      environmentResolver: GitHubTestEnvironment(values: [
        "HOME": "/custom-home", "GH_CONFIG_DIR": "/custom-gh", "XDG_CONFIG_HOME": "/custom-xdg",
        "PATH": "/usr/bin:/bin", "GH_DEBUG": "api", "GH_REPO": "wrong/repo",
      ]))
    _ = await runner.run(.init(currentDirectory: "/repo", arguments: [], timeout: 1))
    let environment = await executor.invocations.first?.environment
    #expect(environment?["HOME"] == "/custom-home")
    #expect(environment?["GH_CONFIG_DIR"] == "/custom-gh")
    #expect(environment?["XDG_CONFIG_HOME"] == "/custom-xdg")
    #expect(environment?["GH_TOKEN"] == nil)
    #expect(environment?["GITHUB_TOKEN"] == nil)
    #expect(environment?["GH_DEBUG"] == nil)
    #expect(environment?["GH_REPO"] == nil)
  }

  @Test func rootlessOrFailedEnvironmentNeverStartsGitHub() async {
    let executor = RecordingGitHubProcessExecutor(.init(
      stdout: Data(), stderr: Data(), exitCode: 0, timedOut: false))
    let runner = GitHubProcessCommandRunner(
      processExecutor: executor, executableURL: URL(fileURLWithPath: "/usr/bin/true"),
      environmentResolver: FailingRepositoryEnvironment())
    for root in ["/", "/repo"] {
      let result = await runner.run(.init(currentDirectory: root, arguments: [], timeout: 1))
      #expect(!result.didStart)
      #expect(result.startFailure == .environmentUnavailable)
      #expect(result.stderr.isEmpty)
    }
    #expect(await executor.invocations.isEmpty)
  }

  @Test func missingExecutableDoesNotUseFixedFallbackPaths() async {
    let executor = RecordingGitHubProcessExecutor(.init(
      stdout: Data(), stderr: Data(), exitCode: 0, timedOut: false))
    let runner = GitHubProcessCommandRunner(
      processExecutor: executor,
      environmentResolver: GitHubTestEnvironment(values: ["PATH": "/missing-tools"]))
    let result = await runner.run(.init(currentDirectory: "/repo", arguments: [], timeout: 1))
    #expect(result.startFailure == .executableMissing)
    #expect(await executor.invocations.isEmpty)
  }

  @Test func commandCannotUseAnotherRootsSnapshot() async {
    let executor = RecordingGitHubProcessExecutor(.init(
      stdout: Data(), stderr: Data(), exitCode: 0, timedOut: false))
    let resolver = CountingRepositoryEnvironment()
    let runner = GitHubProcessCommandRunner(
      processExecutor: executor, executableURL: URL(fileURLWithPath: "/usr/bin/true"),
      environmentResolver: resolver)
    let result = await GitHubEnvironmentScope.withRoot("/repo-a") {
      await runner.run(.init(currentDirectory: "/repo-b", arguments: [], timeout: 1))
    }
    #expect(result.startFailure == .environmentUnavailable)
    #expect(await resolver.calls.isEmpty)
    #expect(await executor.invocations.isEmpty)
  }
}

private actor CountingRepositoryEnvironment: RepositoryEnvironmentResolving {
  var calls: [String] = []
  func resolve(root: String) async throws -> [String: String] {
    calls.append(root)
    await Task.yield()
    return ["GH_TOKEN": root, "PATH": "/usr/bin:/bin"]
  }
}

private struct FailingRepositoryEnvironment: RepositoryEnvironmentResolving {
  func resolve(root: String) async throws -> [String: String] {
    throw NSError(domain: "synthetic-secret-must-not-be-logged", code: 1)
  }
}
