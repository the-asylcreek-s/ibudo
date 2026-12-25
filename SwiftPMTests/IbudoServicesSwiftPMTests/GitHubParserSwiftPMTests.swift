import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitHubParserSwiftPMTests")
struct GitHubParserSwiftPMTests {
  @Test
  func parsesEverySummaryFieldAndDeletedForkConservatively() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "Base/Repo")
    let rows = try GitHubParsers.pullRequests(Data(Self.pullRequestsJSON.utf8), repository: repository)

    #expect(rows.count == 2)
    #expect(rows[0].id.number == 19)
    #expect(rows[0].title == "Ship it")
    #expect(rows[0].state == .open)
    #expect(rows[0].isDraft)
    #expect(rows[0].baseRefName == "main")
    #expect(rows[0].headRefName == "feature")
    #expect(rows[0].headObjectID.rawValue == String(repeating: "a", count: 40))
    #expect(rows[0].headRepositoryID?.nameWithOwner == "fork/repo")
    #expect(rows[0].crossRepository == .yes)
    #expect(rows[0].mergeability == .unknown)
    #expect(rows[0].reviews == [GitHubReview(author: GitHubAuthor(login: "ann"), outcome: .dismissed)])
    #expect(rows[1].reviews.isEmpty)
    #expect(rows[0].url.absoluteString == "https://github.com/Base/Repo/pull/19")
    #expect(rows[1].headRepositoryID == nil)
    #expect(rows[1].crossRepository == .unknown)
  }

  @Test
  func parsesExactListShapeWhenHeadRepositoryOmitsURL() throws {
    let repository = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "briskman-ng/ememo-application")

    let rows = try GitHubParsers.pullRequests(
      Data(Self.pullRequestsWithoutHeadRepositoryURLJSON.utf8), repository: repository)

    #expect(rows.map(\.id.number) == [218, 211])
    #expect(rows.allSatisfy { $0.headRepositoryID == repository })
  }

  @Test
  func enforcesThirtyRowLimit() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let row = Self.pullRequestRow(number: 1)
    let json = "[" + (1...31).map { _ in row }.joined(separator: ",") + "]"
    #expect(throws: GitHubParseError.self) {
      try GitHubParsers.pullRequests(Data(json.utf8), repository: repository)
    }
  }

  @Test
  func parsesCancelZeroChecksAndPendingExitEight() throws {
    let zero = try GitHubParsers.checks(Data("[]".utf8), exitCode: 0)
    let pending = try GitHubParsers.checks(
      Data("[{\"bucket\":\"pass\"},{\"bucket\":\"pending\"},{\"bucket\":\"cancel\"}]".utf8),
      exitCode: 8)

    #expect(zero.overallStatus == .noChecks)
    #expect(pending.counts.pass == 1)
    #expect(pending.counts.pending == 1)
    #expect(pending.counts.cancelled == 1)
    #expect(throws: GitHubParseError.self) {
      try GitHubParsers.checks(Data("[]".utf8), exitCode: 1)
    }
    #expect(throws: GitHubParseError.self) {
      try GitHubParsers.checks(Data("[]".utf8), exitCode: 8)
    }
    #expect(throws: GitHubParseError.self) {
      try GitHubParsers.checks(Data("[{\"bucket\":\"pass\"}]".utf8), exitCode: 8)
    }
  }

  @Test
  func parsesOrdinaryAndQueueAuthorityAndRejectsUnavailableQueueFacts() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let ordinary = try GitHubParsers.mergeAuthority(
      Data(Self.authorityJSON(queue: "null", entry: "null").utf8), repository: repository,
      number: 3, allowedMethods: [.mergeCommit, .squash], defaultMethod: .squash)
    let queued = try GitHubParsers.mergeAuthority(
      Data(Self.authorityJSON(
        queue: "{\"configuration\":{\"mergeMethod\":\"SQUASH\"}}",
        entry: "{\"id\":\"MQE_1\",\"state\":\"QUEUED\"}").utf8),
      repository: repository, number: 3, allowedMethods: [.mergeCommit], defaultMethod: nil)

    #expect(ordinary.mode == .ordinary(allowedMethods: [.mergeCommit, .squash], defaultMethod: .squash))
    #expect(queued.mode == .queueRequired(
      method: .squash, capability: .alreadyQueued,
      entry: try GitHubMergeQueueEntry(id: "MQE_1", status: .queued),
      autoMergeRequest: nil))
    let mergeable = try GitHubParsers.mergeAuthority(
      Data(Self.authorityJSON(
        queue: "{\"configuration\":{\"mergeMethod\":\"SQUASH\"}}",
        entry: "{\"id\":\"MQE_2\",\"state\":\"MERGEABLE\"}").utf8),
      repository: repository, number: 3, allowedMethods: [.mergeCommit], defaultMethod: nil)
    let unmergeable = try GitHubParsers.mergeAuthority(
      Data(Self.authorityJSON(
        queue: "{\"configuration\":{\"mergeMethod\":\"SQUASH\"}}",
        entry: "{\"id\":\"MQE_3\",\"state\":\"UNMERGEABLE\"}").utf8),
      repository: repository, number: 3, allowedMethods: [.mergeCommit], defaultMethod: nil)
    #expect(mergeable.queueEntry?.status == .queued)
    #expect(unmergeable.queueEntry?.status == .blocked)
    #expect(throws: GitHubParseError.self) {
      try GitHubParsers.mergeAuthority(
        Data(Self.authorityJSON(queue: "{}", entry: "null").utf8), repository: repository,
        number: 3, allowedMethods: [.mergeCommit], defaultMethod: nil)
    }
    for nonWireState in ["MERGING", "BLOCKED", "FUTURE_STATE"] {
      #expect(throws: GitHubParseError.authorityUnavailable) {
        try GitHubParsers.mergeAuthority(
          Data(Self.authorityJSON(
            queue: "{\"configuration\":{\"mergeMethod\":\"SQUASH\"}}",
            entry: "{\"id\":\"MQE_X\",\"state\":\"\(nonWireState)\"}").utf8),
          repository: repository, number: 3, allowedMethods: [.mergeCommit], defaultMethod: nil)
      }
    }
    #expect(throws: GitHubParseError.authorityUnavailable) {
      let unavailable = Self.authorityJSON(
        queue: "{\"configuration\":{\"mergeMethod\":\"SQUASH\"}}", entry: "null"
      ).replacingOccurrences(
        of: "\"viewerCanEnableAutoMerge\":true",
        with: "\"viewerCanEnableAutoMerge\":null")
      _ = try GitHubParsers.mergeAuthority(
        Data(unavailable.utf8), repository: repository, number: 3,
        allowedMethods: [.mergeCommit], defaultMethod: nil)
    }
    for partial in [
      Self.authorityJSON(queue: "null", entry: "null")
        .replacingOccurrences(of: "{\"data\":", with: "{\"errors\":[{\"message\":\"hidden\"}],\"data\":"),
      "{\"errors\":[{\"message\":\"forbidden\"}],\"data\":{\"repository\":null}}",
    ] {
      #expect(throws: GitHubParseError.authorityUnavailable) {
        try GitHubParsers.mergeAuthority(
          Data(partial.utf8), repository: repository, number: 3,
          allowedMethods: [.mergeCommit], defaultMethod: .mergeCommit)
      }
    }
  }

  @Test
  func parsesExactAutoMergeRequestAndRejectsMismatchUnknownOrPartialTruth() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let queue = "{\"configuration\":{\"mergeMethod\":\"SQUASH\"}}"
    let autoMerge = try GitHubParsers.mergeAuthority(
      Data(Self.authorityJSON(
        queue: queue, entry: "null",
        autoMergeRequest: "{\"mergeMethod\":\"SQUASH\"}").utf8),
      repository: repository, number: 3, allowedMethods: [.mergeCommit], defaultMethod: nil)

    #expect(autoMerge.mode == .queueRequired(
      method: .squash, capability: .alreadyQueued, entry: nil,
      autoMergeRequest: GitHubAutoMergeRequest(method: .squash)))
    for invalid in [
      Self.authorityJSON(
        queue: queue, entry: "null",
        autoMergeRequest: "{\"mergeMethod\":\"REBASE\"}"),
      Self.authorityJSON(
        queue: queue, entry: "null",
        autoMergeRequest: "{\"mergeMethod\":\"FUTURE\"}"),
      Self.authorityJSON(queue: queue, entry: "null", autoMergeRequest: nil),
    ] {
      #expect(throws: GitHubParseError.authorityUnavailable) {
        try GitHubParsers.mergeAuthority(
          Data(invalid.utf8), repository: repository, number: 3,
          allowedMethods: [.mergeCommit], defaultMethod: nil)
      }
    }
  }

  @Test
  func parsesReviewDecisionAndTreatsUnknownValuesAsAbsent() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    func decision(_ value: String) throws -> GitHubReviewDecision? {
      let json = Self.pullRequestRow(number: 1).replacingOccurrences(
        of: "\"mergeable\":", with: "\"reviewDecision\":\(value),\"mergeable\":")
      return try GitHubParsers.pullRequests(Data("[\(json)]".utf8), repository: repository)[0]
        .reviewDecision
    }
    #expect(try decision("\"REVIEW_REQUIRED\"") == .reviewRequired)
    #expect(try decision("\"CHANGES_REQUESTED\"") == .changesRequested)
    #expect(try decision("null") == nil)
    #expect(try decision("\"FUTURE_VALUE\"") == nil)
  }

  @Test
  func unknownPullRequestStateFailsInsteadOfBecomingOpen() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "o/r")
    let json = Self.pullRequestRow(number: 1).replacingOccurrences(
      of: "\"state\":\"OPEN\"", with: "\"state\":\"FUTURE_STATE\"")
    #expect(throws: GitHubParseError.self) {
      try GitHubParsers.pullRequests(Data("[\(json)]".utf8), repository: repository)
    }
  }

  @Test
  func currentPullRequestRejectsMalformedTargetAndMatchingHeadObjectIDs() throws {
    let base = try GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")
    let head = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repo")
    let expected = try GitObjectID(String(repeating: "a", count: 40))
    let row = Self.currentPullRequestRow(headObjectID: "not-an-object-id")

    #expect(throws: GitHubParseError.malformedOutput) {
      try GitHubParsers.currentPullRequests(
        Data(Self.currentPullRequestJSON(targetObjectID: "not-an-object-id", nodes: []).utf8),
        baseRepository: base, headRepository: head, headRefName: "topic",
        expectedHeadObjectID: expected)
    }
    #expect(throws: GitHubParseError.malformedOutput) {
      try GitHubParsers.currentPullRequests(
        Data(Self.currentPullRequestJSON(
          targetObjectID: expected.rawValue, nodes: [row]).utf8),
        baseRepository: base, headRepository: head, headRefName: "topic",
        expectedHeadObjectID: expected)
    }
  }

  @Test
  func resolvedRepositoryConstructionRejectsInvalidMetadataAndIdentity() throws {
    let id = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")

    #expect(throws: GitHubContractValidationError.self) {
      try GitHubResolvedRepository(
        id: id, url: URL(string: "ssh://github.com/owner/repo")!, defaultBranch: "main",
        allowedMergeMethods: [.squash], defaultMergeMethod: .squash)
    }
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubResolvedRepository(
        id: id, url: URL(string: "https://github.com/owner/repo")!,
        defaultBranch: "topic..name", allowedMergeMethods: [.squash], defaultMergeMethod: .squash)
    }
    #expect(throws: GitHubContractValidationError.self) {
      try GitHubResolvedRepository(
        id: id, url: URL(string: "https://github.com/other/repo")!, defaultBranch: "main",
        allowedMergeMethods: [.squash], defaultMergeMethod: .squash)
    }
  }

  private static let pullRequestsJSON = "[\(pullRequestRow(number: 19)),\(pullRequestRow(number: 20, deleted: true))]"

  private static let pullRequestsWithoutHeadRepositoryURLJSON = """
    [{"baseRefName":"dev","headRefName":"bugfix/project-view-enum-validation",
    "headRefOid":"b486d011752e54d620105533b7b677efbeda4a14",
    "headRepository":{"id":"R_REPOSITORY","name":"ememo-application",
    "nameWithOwner":"briskman-ng/ememo-application"},"isCrossRepository":false,
    "isDraft":false,"mergeable":"MERGEABLE","number":218,
    "state":"OPEN","title":"Validate a project list parameter",
    "updatedAt":"2026-07-31T08:35:39Z",
    "url":"https://github.com/briskman-ng/ememo-application/pull/218"},
    {"baseRefName":"dev","headRefName":"feat/remita-integration",
    "headRefOid":"641062f06555776d9835ed27d6f501113e330531",
    "headRepository":{"id":"R_REPOSITORY","name":"ememo-application",
    "nameWithOwner":"briskman-ng/ememo-application"},"isCrossRepository":false,
    "isDraft":false,"mergeable":"MERGEABLE","number":211,
    "state":"OPEN","title":"Enforce payment route permissions",
    "updatedAt":"2026-07-29T12:38:02Z",
    "url":"https://github.com/briskman-ng/ememo-application/pull/211"}]
    """

  private static func pullRequestRow(number: Int, deleted: Bool = false) -> String {
    """
    {"number":\(number),"title":"Ship it","state":"OPEN","isDraft":true,
    "baseRefName":"main","headRefName":"feature","headRefOid":"\(String(repeating: "a", count: 40))",
    "headRepository":\(deleted ? "null" : "{\"nameWithOwner\":\"Fork/Repo\",\"url\":\"https://github.com/Fork/Repo\"}"),
    "isCrossRepository":\(deleted ? "null" : "true"),"mergeable":"FUTURE_VALUE",
    "latestOpinionatedReviews":\(deleted ? "null" : "{\"nodes\":[null,{\"state\":\"COMMENTED\",\"author\":null},{\"state\":\"DISMISSED\",\"author\":{\"login\":\"ann\"}}]}"),
    "url":"https://github.com/Base/Repo/pull/19",
    "updatedAt":"2026-07-30T12:34:56Z"}
    """
  }

  private static func authorityJSON(
    queue: String, entry: String, autoMergeRequest: String? = "null"
  ) -> String {
    let autoMergeField = autoMergeRequest.map { ",\"autoMergeRequest\":\($0)" } ?? ""
    return """
    {"data":{"repository":{"pullRequest":{"baseRefName":"main",
    "viewerCanEnableAutoMerge":true,"mergeQueue":\(queue),"mergeQueueEntry":\(entry)\(autoMergeField)}}}}
    """
  }

  private static func currentPullRequestJSON(targetObjectID: String, nodes: [String]) -> String {
    """
    {"data":{"repository":{"ref":{"target":{"oid":"\(targetObjectID)"},
    "associatedPullRequests":{"nodes":[\(nodes.joined(separator: ","))]}}}}}
    """
  }

  private static func currentPullRequestRow(headObjectID: String) -> String {
    """
    {"number":1,"title":"Topic","state":"OPEN","isDraft":false,
    "baseRefName":"main","headRefName":"topic","headRefOid":"\(headObjectID)",
    "repository":{"nameWithOwner":"base/repo","url":"https://github.com/base/repo"},
    "headRepository":{"nameWithOwner":"fork/repo","url":"https://github.com/fork/repo"},
    "isCrossRepository":true,"mergeable":"UNKNOWN",
    "url":"https://github.com/base/repo/pull/1","updatedAt":"2026-07-30T12:34:56Z"}
    """
  }
}
