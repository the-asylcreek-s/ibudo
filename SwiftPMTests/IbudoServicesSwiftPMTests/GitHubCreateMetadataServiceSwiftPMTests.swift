import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite
struct GitHubCreateMetadataServiceSwiftPMTests {
  @Test
  func searchesReviewersAcrossUsersAndTeams() async throws {
    let runner = RecordingGitHubRunner([
      .success(
        """
        {"data":{"viewer":{"login":"me"},"repository":{"collaborators":{"nodes":[{"login":"alice","name":"Alice"},{"login":"me","name":"Me"}]},"owner":{"__typename":"Organization","teams":{"nodes":[{"slug":"platform","name":"Platform"}]}}}}}
        """)
    ])
    let service = GitHubCreateMetadataService(commandRunner: runner)
    let repository = try GitHubRepositoryID(
      host: "git.example.test", nameWithOwner: "Acme/Widgets")

    let options = try await service.search(
      repository: repository, field: .reviewer, query: "ali")

    #expect(
      options == [
        GitHubCreateMetadataOption(value: "alice", displayName: "Alice"),
        GitHubCreateMetadataOption(
          value: "acme/platform", displayName: "Platform (acme/platform)"),
      ])
    let request = await runner.requests.first
    #expect(
      request?.arguments
        == ["api", "graphql", "--hostname", "git.example.test", "--input", "-"])
    let input = try #require(request?.standardInput)
    let object = try #require(
      JSONSerialization.jsonObject(with: input) as? [String: Any])
    let variables = try #require(object["variables"] as? [String: String])
    #expect(variables == ["owner": "acme", "name": "widgets", "query": "ali"])
  }

  @Test
  func searchesAssignableActorsAcrossActorTypes() async throws {
    let runner = RecordingGitHubRunner([
      .success(
        """
        {"data":{"repository":{"suggestedActors":{"nodes":[{"__typename":"User","login":"alice","name":"Alice"},{"__typename":"Bot","login":"copilot-swe-agent","name":""},{"__typename":"Mannequin","login":"legacy-user"}]}}}}
        """)
    ])
    let service = GitHubCreateMetadataService(commandRunner: runner)
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")

    let options = try await service.search(
      repository: repository, field: .assignee, query: "a")

    #expect(
      options == [
        GitHubCreateMetadataOption(value: "alice", displayName: "Alice"),
        GitHubCreateMetadataOption(
          value: "copilot-swe-agent", displayName: "copilot-swe-agent"),
        GitHubCreateMetadataOption(value: "legacy-user", displayName: "legacy-user"),
      ])
    let request = await runner.requests.first
    let input = try #require(request?.standardInput)
    let object = try #require(
      JSONSerialization.jsonObject(with: input) as? [String: Any])
    let graphQL = try #require(object["query"] as? String)
    #expect(graphQL.contains("nodes { __typename login"))
  }

  @Test
  func searchesRepositoryLabels() async throws {
    let runner = RecordingGitHubRunner([
      .success(
        """
        {"data":{"repository":{"labels":{"nodes":[{"name":"enhancement"},{"name":"help wanted"}]}}}}
        """)
    ])
    let service = GitHubCreateMetadataService(commandRunner: runner)
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")

    let options = try await service.search(
      repository: repository, field: .label, query: "help")

    #expect(
      options == [
        GitHubCreateMetadataOption(value: "enhancement", displayName: "enhancement"),
        GitHubCreateMetadataOption(value: "help wanted", displayName: "help wanted"),
      ])
  }
}
