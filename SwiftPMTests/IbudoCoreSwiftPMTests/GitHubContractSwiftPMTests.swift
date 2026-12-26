import Foundation
import Testing

@testable import IbudoCore

@Suite("GitHubContract")
struct GitHubContractSwiftPMTests {
  @Test
  func repositoryAndPullRequestIdentitiesNormalizeAndValidate() throws {
    let repository = try GitHubRepositoryID(host: "GitHub.COM", nameWithOwner: "OpenAI/Codex")
    #expect(repository.host == "github.com")
    #expect(repository.nameWithOwner == "openai/codex")
    #expect(repository.repositorySelector == "openai/codex")

    let enterprise = try GitHubRepositoryID(
      host: "GitHub.Example.COM", nameWithOwner: "Team/Project")
    #expect(enterprise.repositorySelector == "github.example.com/team/project")
    #expect(try GitHubPullRequestID(repositoryID: repository, number: 42).number == 42)

    for invalid in ["", "github.com/path", ".github.com", "github..com"] {
      #expect(throws: GitHubContractValidationError.self) {
        try GitHubRepositoryID(host: invalid, nameWithOwner: "owner/repo")
      }
    }
    for invalid in ["", "owner", "owner/repo/extra", "owner repo/name", "owner/.git"] {
      #expect(throws: GitHubContractValidationError.self) {
        try GitHubRepositoryID(host: "github.com", nameWithOwner: invalid)
      }
    }
    for padded in [(" github.com", "owner/repo"), ("github.com", "owner/repo ")] {
      #expect(throws: GitHubContractValidationError.self) {
        try GitHubRepositoryID(host: padded.0, nameWithOwner: padded.1)
      }
    }
    for invalid in [0, -1, GitHubPullRequestID.maximumNumber + 1] {
      #expect(throws: GitHubContractValidationError.self) {
        try GitHubPullRequestID(repositoryID: repository, number: invalid)
      }
    }
  }

  @Test
  func codableIdentityCannotBypassValidation() throws {
    let data = Data(#"{"host":"github.com","nameWithOwner":"missing-slash"}"#.utf8)
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubRepositoryID.self, from: data)
    }
    let padded = Data(#"{"host":"github.com ","nameWithOwner":"owner/repo"}"#.utf8)
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(GitHubRepositoryID.self, from: padded)
    }
  }

  @Test
  func deletedForkSummaryKeepsBaseRepositoryRowIdentity() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let id = try GitHubPullRequestID(repositoryID: repository, number: 19)
    let summary = try GitHubPullRequestSummary(
      id: id,
      title: "Retain historical pull request",
      state: .merged,
      isDraft: false,
      baseRefName: "main",
      headRefName: "feature",
      headObjectID: GitObjectID(String(repeating: "a", count: 40)),
      headRepositoryID: nil,
      crossRepository: .unknown,
      mergeability: .unknown,
      url: URL(string: "https://github.com/base/project/pull/19")!,
      updatedAt: Date(timeIntervalSince1970: 100)
    )

    #expect(summary.id == id)
    #expect(summary.headRepositoryID == nil)
    #expect(summary.crossRepository == .unknown)
  }

  @Test
  func recordsSavedBeforeReviewsAndCheckNamesStillDecode() throws {
    let summary = try JSONDecoder().decode(
      GitHubPullRequestSummary.self,
      from: Data(
        #"""
        {"id":{"repositoryID":{"host":"github.com","nameWithOwner":"base/project"},"number":7},
        "title":"Old row","state":"open","isDraft":false,"baseRefName":"main",
        "headRefName":"feature","headObjectID":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        "crossRepository":"no","mergeability":"mergeable","mergeState":"clean",
        "url":"https://github.com/base/project/pull/7","updatedAt":0}
        """#.replacingOccurrences(
          of: #""aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa""#,
          with: String(
            decoding: JSONEncoder().encode(GitObjectID(String(repeating: "a", count: 40))),
            as: UTF8.self)
        ).utf8))
    #expect(summary.reviews.isEmpty)

    let checks = try JSONDecoder().decode(
      GitHubCheckSummary.self,
      from: Data(
        #"{"counts":{"pass":1,"fail":0,"pending":0,"skipping":0,"cancelled":0,"unknown":0}}"#.utf8))
    #expect(checks == GitHubCheckSummary(counts: try GitHubCheckCounts(pass: 1)))
  }

  @Test
  func summariesRejectUnboundedOrUnsafeFields() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let id = try GitHubPullRequestID(repositoryID: repository, number: 1)
    let objectID = try GitObjectID(String(repeating: "b", count: 40))

    #expect(throws: GitHubContractValidationError.self) {
      try GitHubPullRequestSummary(
        id: id,
        title: String(repeating: "x", count: GitHubPullRequestSummary.maximumTitleLength + 1),
        state: .open,
        isDraft: false,
        baseRefName: "main",
        headRefName: "feature",
        headObjectID: objectID,
        headRepositoryID: repository,
        crossRepository: .no,
        mergeability: .mergeable,
        url: URL(string: "https://github.com/base/project/pull/1")!,
        updatedAt: .now
      )
    }
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubPullRequestSummary(
        id: id, title: "Title", state: .open, isDraft: false, baseRefName: "main",
        headRefName: "feature", headObjectID: objectID, headRepositoryID: repository,
        crossRepository: .no, mergeability: .mergeable,
        url: URL(string: "file:///tmp/pr")!, updatedAt: .now)
    }
  }

  @Test
  func filtersAndQueryIdentitiesBindEveryAcceptedInput() throws {
    #expect(GitHubPullRequestFilter.initial == .open)
    #expect(GitHubPullRequestFilter.allCases == [.open, .closed, .merged, .all])
    #expect(GitHubPullRequestListQuery.maximumCount == 30)

    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/project")
    let headRepository = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "contributor/project")
    let head = try GitHubHeadRefIdentity(
      repositoryID: headRepository, fullRef: "refs/heads/feature",
      objectID: try GitObjectID(String(repeating: "c", count: 40)))
    let current = try GitHubCurrentBranchQueryIdentity(
      repositoryID: repository, localFullRef: "refs/heads/feature",
      localHeadObjectID: GitObjectID(String(repeating: "d", count: 40)), head: head,
      generation: 7)
    let list = try GitHubPullRequestListQuery(
      repositoryID: repository, filter: .merged, generation: 8)

    #expect(current.localFullRef == "refs/heads/feature")
    #expect(current.head == head)
    #expect(current.generation == 7)
    #expect(list.filter == .merged)
    #expect(list.generation == 8)
  }
}
