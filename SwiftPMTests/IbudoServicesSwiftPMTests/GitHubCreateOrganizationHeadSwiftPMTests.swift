import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubCreateOrganizationHeadSwiftPMTests")
struct GitHubCreateOrganizationHeadSwiftPMTests {
  @Test func sameRepositoryOrganizationUsesBareHeadAfterPush() async throws {
    let localOID = try GitObjectID(String(repeating: "a", count: 40))
    let remoteOID = try GitObjectID(String(repeating: "b", count: 40))
    let repository = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "deelaa-marketplace/eticketing-frontend")
    let before = try input(
      repository: repository, localOID: localOID, remoteOID: remoteOID, ahead: 1)
    let after = try input(repository: repository, localOID: localOID, remoteOID: localOID, ahead: 0)
    let beforeHead = try head(repository: repository, objectID: remoteOID)
    let afterHead = try head(repository: repository, objectID: localOID)
    let inputs = OrganizationCreateInputSequence([before, before, after])
    let heads = OrganizationCreateHeadSequence([beforeHead, beforeHead, afterHead])
    let consequences = OrganizationCreateConsequenceSequence([false, false, false, true])
    let git = OrganizationCreateGitRunner()
    let gh = RecordingGitHubRunner([.success("{}")])
    let coordinator = GitHubOperationCoordinator(
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    try await coordinator.restoreUnresolved()
    let service = GitHubCreateService(
      executor: gh, gitRunner: git, operationQueue: GitOperationQueue(),
      operationCoordinator: coordinator, observeLocal: { try await inputs.next() },
      observeHead: { _, _ in try await heads.next() },
      readConsequence: { _ in try await consequences.next() },
      refreshLocalTruth: { _ in }, refreshApplied: { _ in })
    let authorization = try #require(
      service.authorize(before, liveHead: beforeHead).authorization)

    let result = await service.submit(
      authorization, title: "Require tour guide", body: Data(), draft: false,
      operationID: "organization-head")

    #expect(result.outcome == .applied)
    #expect(result.pushSucceeded)
    let request = try #require(await gh.requests.first)
    let payload = try #require(JSONSerialization.jsonObject(with: request.body!) as? [String: Any])
    #expect(request.path == "repos/deelaa-marketplace/eticketing-frontend/pulls")
    #expect(payload["head"] as? String == "implement-is-tour-guide-required")
  }

  private func input(
    repository: GitHubRepositoryID, localOID: GitObjectID,
    remoteOID: GitObjectID, ahead: Int
  ) throws -> GitHubCreatePolicyInput {
    try GitHubCreatePolicyInput(
      localRepositoryID: GitRepositoryID(root: "/repo"), contextGeneration: 1,
      localFullRef: "refs/heads/implement-is-tour-guide-required",
      localHeadObjectID: localOID, baseRepositoryID: repository,
      baseRefName: "develop", headRepositoryID: repository,
      headFullRef: "refs/heads/implement-is-tour-guide-required", existingPullRequest: false,
      upstream: GitHubCreateUpstreamObservation(
        remoteName: "origin", repositoryID: repository,
        remoteTrackingFullRef: "refs/remotes/origin/implement-is-tour-guide-required",
        objectID: remoteOID, ahead: ahead, behind: 0), selectedRemote: nil)
  }

  private func head(
    repository: GitHubRepositoryID, objectID: GitObjectID
  ) throws -> GitHubCreateHeadObservation {
    try GitHubCreateHeadObservation(
      repositoryID: repository,
      fullRef: "refs/heads/implement-is-tour-guide-required", objectID: objectID,
      ownerKind: .organization, ownerLogin: "deelaa-marketplace")
  }
}

private actor OrganizationCreateInputSequence {
  private var values: [GitHubCreatePolicyInput]
  init(_ values: [GitHubCreatePolicyInput]) { self.values = values }
  func next() throws -> GitHubCreatePolicyInput { values.removeFirst() }
}

private actor OrganizationCreateHeadSequence {
  private var values: [GitHubCreateHeadObservation]
  init(_ values: [GitHubCreateHeadObservation]) { self.values = values }
  func next() throws -> GitHubCreateHeadObservation { values.removeFirst() }
}

private actor OrganizationCreateConsequenceSequence {
  private var values: [Bool]
  init(_ values: [Bool]) { self.values = values }
  func next() throws -> Bool { values.removeFirst() }
}

private actor OrganizationCreateGitRunner: GitCommandRunning {
  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    let isAddress = request.arguments.starts(with: ["remote", "get-url"])
    let address = "https://github.com/deelaa-marketplace/eticketing-frontend.git"
    return .succeeded(stdout: Data((isAddress ? address : "").utf8), stderr: Data())
  }
}
