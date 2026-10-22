import Foundation
import IbudoServices
import Testing

struct GitHubTestEnvironment: RepositoryEnvironmentResolving {
  var values: [String: String] = ["PATH": "/usr/bin:/bin", "HOME": "/test-home", "GH_TOKEN": "fixture-token"]
  func resolve(root: String) async throws -> [String: String] { values }
}

@Suite("GitHubEnvironmentScopeSwiftPMTests")
struct GitHubEnvironmentScopeSwiftPMTests {
  @Test func snapshotSharesEnvironmentAndCredentialThenRefreshesNextWorkflow() async throws {
    let environment = CountingRepositoryEnvironment()
    let credentials = CountingGitHubCredentials()
    for _ in 0..<2 {
      try await GitHubEnvironmentScope.withRoot("/repo-a") {
        let scope = try #require(GitHubEnvironmentScope.current)
        async let one = scope.environment(using: environment)
        async let two = scope.environment(using: environment)
        let (first, second) = try await (one, two)
        #expect(first == second)
        async let tokenA = scope.token(host: "github.com", environment: first, using: credentials)
        async let tokenB = scope.token(host: "github.com", environment: second, using: credentials)
        #expect(try await tokenA == tokenB)
      }
    }
    #expect(await environment.calls == ["/repo-a", "/repo-a"])
    #expect(await credentials.roots == ["/repo-a", "/repo-a"])
  }

  @Test func simultaneousRootsKeepCredentialSnapshotsSeparate() async throws {
    let environment = CountingRepositoryEnvironment()
    let credentials = CountingGitHubCredentials()
    try await withThrowingTaskGroup(of: Void.self) { group in
      for root in ["/repo-a", "/repo-b"] {
        group.addTask {
          try await GitHubEnvironmentScope.withRoot(root) {
            let scope = try #require(GitHubEnvironmentScope.current)
            let values = try await scope.environment(using: environment)
            #expect(
              try await scope.token(host: "github.com", environment: values, using: credentials)
                == root)
          }
        }
      }
      try await group.waitForAll()
    }
    #expect(Set(await credentials.roots) == ["/repo-a", "/repo-b"])
  }

  @Test func missingScopeAndFailedEnvironmentNeverDispatch() async {
    let executor = GitHubLocalHTTPExecutor(environmentResolver: FailingRepositoryEnvironment())
    let request = GitHubHTTPRequest(host: "github.com", path: "user")
    let rootless = await executor.execute(request)
    #expect(rootless.outcome == .notDispatched)
    #expect(rootless.failure == .environmentUnavailable)
    let failed = await GitHubEnvironmentScope.withRoot("/repo") { await executor.execute(request) }
    #expect(failed.outcome == .notDispatched)
    #expect(failed.failure == .environmentUnavailable)
    #expect(failed.body.isEmpty)
  }
}

private actor CountingRepositoryEnvironment: RepositoryEnvironmentResolving {
  var calls: [String] = []
  func resolve(root: String) async throws -> [String: String] {
    calls.append(root)
    await Task.yield()
    return ["GH_TOKEN": root]
  }
}
private actor CountingGitHubCredentials: GitHubCredentialResolving {
  var roots: [String] = []
  func token(host: String, root: String, environment: [String: String]) async throws -> String {
    roots.append(root)
    await Task.yield()
    return environment["GH_TOKEN"]!
  }
}
private struct FailingRepositoryEnvironment: RepositoryEnvironmentResolving {
  func resolve(root: String) async throws -> [String: String] {
    throw NSError(domain: "synthetic-private-error", code: 1)
  }
}
