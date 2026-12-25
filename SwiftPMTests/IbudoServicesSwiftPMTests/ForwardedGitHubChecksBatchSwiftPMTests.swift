import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

@Suite("ForwardedGitHubChecksBatchSwiftPMTests")
struct ForwardedGitHubChecksBatchSwiftPMTests {
  private let repository = try! GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")

  private func checks(
    _ numbers: ClosedRange<Int>, owner transport: GitHubOwnerStub
  ) async throws -> GitHubCheckBatchResults {
    let ids = numbers.map { try! GitHubPullRequestID(repositoryID: repository, number: $0) }
    return try await asking(transport) { await $0.checksBatch(ids) }
  }

  private func asking<Value: Sendable>(
    _ transport: GitHubOwnerStub, _ read: @Sendable (GitHubService) async throws -> Value
  ) async throws -> Value {
    let client = ServerServiceClient(transport: transport)
    let handshake = try await client.handshake()
    let binding = ServerGitRepositoryBinding(
      identity: handshake.cursor.identity, repository: .init(root: "/repo", token: "binding"))
    let owner = try ServerGitHubService.forwarded(
      client: client, handshake: handshake, binding: binding)
    let backend = GitHubRemoteBackend(
      server: ServerGitService(client: client), binding: binding, forwardedGitHub: owner)
    return try await GitHubEnvironmentScope.withRepository(binding.repositoryID, backend: backend) {
      try await read(GitHubService(executor: RejectingGitHubHTTP()))
    }
  }

  @Test func anOwnerWithoutStatusDetailReportsItAsUnsupported() async throws {
    let transport = GitHubOwnerStub(supportsChecks: true)
    let id = try GitHubPullRequestID(repositoryID: repository, number: 1)

    await #expect(throws: ServerServiceError.unsupported) {
      try await asking(transport) { try await $0.pullRequestStatusDetail(id) }
    }
    #expect(await transport.operations == [])
  }

  @Test func oneOwnerRequestReadsEveryPullRequestAndPagesOnlyTheOneThatReportsAnotherPage() async throws {
    let transport = GitHubOwnerStub(supportsChecks: true, supportsChecksBatch: true)

    let results = try await checks(1...20, owner: transport)

    #expect(await transport.operations == ["github.pr.checksBatch:", "github.pr.checks:"])
    #expect(results.count == 20)
    let id = { try! GitHubPullRequestID(repositoryID: repository, number: $0) }
    #expect(try results[id(1)]?.get().counts.pass == 1)
    #expect(try results[id(1)]?.get().headObjectID == GitObjectID(String(repeating: "a", count: 40)))
    #expect(try results[id(4)]?.get().counts.pass == 2)
    // The owner reports an unreadable pull request as null; it fails alone.
    #expect(throws: GitHubServiceError.malformedOutput) { try results[id(3)]?.get() }
  }

  @Test func anOwnerWithoutChecksBatchIsReadOnePullRequestAtATime() async throws {
    let transport = GitHubOwnerStub(supportsChecks: true)

    let results = try await checks(1...3, owner: transport)

    #expect(await transport.operations == Array(repeating: "github.pr.checks:", count: 3))
    #expect(results.count == 3)
    for (_, result) in results { #expect(try result.get().counts.pass == 1) }
  }
}

private struct RejectingGitHubHTTP: GitHubHTTPExecuting {
  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    Issue.record("Forwarded checks must use the typed owner client")
    return .init(outcome: .notDispatched, failure: .invalidRequest)
  }
}
