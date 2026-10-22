import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

/// Opt-in, read-only acceptance against the user's existing repository environment.
struct GitHubLiveAPIAcceptanceTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_GITHUB_API_ROOT"] != nil))
  func repositoryReadsWithConfiguredCredentials() async throws {
    let root = try #require(ProcessInfo.processInfo.environment["IBUDO_GITHUB_API_ROOT"])
    let expectsToken = ProcessInfo.processInfo.environment["IBUDO_GITHUB_API_AUTH"] == "token"
    try await GitHubEnvironmentScope.withRoot(root) {
      let scope = try #require(GitHubEnvironmentScope.current)
      let environment = try await scope.environment(using: RepositoryEnvironmentResolver())
      #expect(
        (GitHubCredentialResolver.environmentToken(host: "github.com", environment: environment)
          != nil) == expectsToken)
      _ = try await scope.token(
        host: "github.com", environment: environment, using: GitHubCredentialResolver())
      print("Live GitHub credential resolved for expected mode")
      let service = GitHubService(timeout: 30)
      let repository = try await service.resolveRepository(at: root)
      let rows = try await service.pullRequests(
        .init(repositoryID: repository.id, filter: .all, generation: 1))
      if let row = rows.first {
        let detail = try await service.pullRequestDetail(row.id)
        #expect(detail.summary.id == row.id)
      }
      print(
        "Live GitHub API acceptance: \(repository.id.nameWithOwner), \(rows.count) PRs, credential mode \(expectsToken ? "repository token" : "stored login")"
      )
    }
  }
}
