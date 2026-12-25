import Foundation
import IbudoCore

public typealias GitHubCheckBatchResults = [GitHubPullRequestID: Result<GitHubCheckSummary, any Error>]

struct GitHubCheckReader: Sendable {
  static let batchSize = 8
  static let batchConcurrency = 4
  /// What one `github.pr.checksBatch` request may carry; the owner splits it into
  /// `batchSize` aliases per query.
  static let forwardedBatchSize = 30

  let executor: any GitHubHTTPExecuting
  let timeout: TimeInterval

  /// The single paged read also asks for links; the batch leaves them out.
  private static func contexts(after: Bool) -> String {
    """
    headRefOid mergeStateStatus statusCheckRollup {
      contexts(first:100\(after ? ",after:$cursor" : "")) { pageInfo { hasNextPage endCursor } nodes {
        __typename
        ... on CheckRun { name status conclusion startedAt\(after ? " detailsUrl" : "") checkSuite { workflowRun { event workflow { name } } } }
        ... on StatusContext { context state\(after ? " targetUrl" : "") }
      } }
    }
    """
  }

  private static let statusFields = """
    latestOpinionatedReviews(first:20) { nodes { state bodyText submittedAt author { login avatarUrl(size:64) } } }
    reviewRequests(first:20) { nodes { requestedReviewer {
      __typename
      ... on User { login avatarUrl(size:64) }
      ... on Bot { login }
      ... on Mannequin { login }
      ... on Team { name }
    } } }
    comments { totalCount }
    """

  func read(_ id: GitHubPullRequestID) async throws -> GitHubCheckSummary {
    try await finish(id, progress: Progress(), started: Date())
  }

  func statusDetail(_ id: GitHubPullRequestID) async throws -> GitHubPullRequestStatusDetail {
    let started = Date()
    let body = try await pageBody(
      id, selection: "\(Self.contexts(after: true)) \(Self.statusFields)",
      forwarded: .statusDetail(number: id.number), cursor: nil, remaining: timeout)
    guard let repository = try decode(SingleRepository<StatusWire>.self, from: body) else {
      throw GitHubServiceError.repositoryUnresolved
    }
    guard let status = repository.pullRequest else { throw GitHubServiceError.malformedOutput }
    var progress = Progress()
    let checks: GitHubCheckSummary
    if let summary = try progress.accept(try pullRequest(from: body)) {
      checks = summary
    } else {
      checks = try await finish(id, progress: progress, started: started)
    }
    return status.detail(checks: checks)
  }

  /// Reads page one of up to `batchSize` pull requests per request, with bounded concurrency,
  /// and pages on only for a pull request that reports another page.
  func readMany(_ ids: [GitHubPullRequestID]) async -> GitHubCheckBatchResults {
    let forwarded = GitHubService(executor: executor, timeout: timeout).forwardedOwner != nil
    let size = forwarded ? Self.forwardedBatchSize : Self.batchSize
    var chunks: [[GitHubPullRequestID]] = []
    for group in Dictionary(grouping: ids, by: \.repositoryID).values {
      chunks += stride(from: 0, to: group.count, by: size).map {
        Array(group[$0..<min($0 + size, group.count)])
      }
    }
    return await withTaskGroup(of: GitHubCheckBatchResults.self) { group in
      var results: GitHubCheckBatchResults = [:]
      var next = 0
      for _ in 0..<min(Self.batchConcurrency, chunks.count) {
        let chunk = chunks[next]
        next += 1
        group.addTask { await readChunk(chunk) }
      }
      for await partial in group {
        results.merge(partial) { _, new in new }
        if next < chunks.count {
          let chunk = chunks[next]
          next += 1
          group.addTask { await readChunk(chunk) }
        }
      }
      return results
    }
  }

  private func readChunk(_ ids: [GitHubPullRequestID]) async -> GitHubCheckBatchResults {
    guard ids.count > 1 else { return await readIndividually(ids) }
    let started = Date()
    let wires: [String: PullRequestWire?]
    do {
      wires = try await firstPages(ids)
    } catch ServerServiceError.unsupported {
      // An owner that does not advertise github.pr.checksBatch.
      return await readIndividually(ids)
    } catch ServerServiceError.remote(let code, _)
      where ["unsupported_method", "invalid_request", "too_large"].contains(code)
    {
      return await readIndividually(ids)
    } catch GitHubServiceError.malformedOutput {
      // One unreadable pull request (for example a deleted one) must not fail the others.
      return await readIndividually(ids)
    } catch {
      return Dictionary(uniqueKeysWithValues: ids.map { ($0, .failure(error)) })
    }
    var results: GitHubCheckBatchResults = [:]
    for (index, id) in ids.enumerated() {
      var progress = Progress()
      do {
        if let summary = try progress.accept(wires["p\(index)"] ?? nil) {
          results[id] = .success(summary)
        } else {
          results[id] = .success(try await finish(id, progress: progress, started: started))
        }
      } catch {
        results[id] = .failure(error)
      }
    }
    return results
  }

  private func readIndividually(_ ids: [GitHubPullRequestID]) async -> GitHubCheckBatchResults {
    await withTaskGroup(of: (GitHubPullRequestID, Result<GitHubCheckSummary, any Error>).self) {
      group in
      for id in ids {
        group.addTask {
          do { return (id, .success(try await read(id))) } catch { return (id, .failure(error)) }
        }
      }
      var results: GitHubCheckBatchResults = [:]
      for await (id, result) in group { results[id] = result }
      return results
    }
  }

  private func firstPages(_ ids: [GitHubPullRequestID]) async throws -> [String: PullRequestWire?] {
    let repositoryID = ids[0].repositoryID
    let service = GitHubService(executor: executor, timeout: timeout)
    if service.forwardedOwner != nil {
      let body = try JSONEncoder().encode(
        try await service.readForwarded(
          .checksBatch(numbers: ids.map(\.number)), repository: repositoryID
        ).data)
      guard let batch = try? JSONDecoder().decode(ForwardedBatch.self, from: body) else {
        throw GitHubServiceError.malformedOutput
      }
      var wires: [String: PullRequestWire?] = [:]
      for (index, id) in ids.enumerated() { wires["p\(index)"] = batch.pullRequests[String(id.number)] ?? nil }
      return wires
    }
    let parts = repositoryID.nameWithOwner.split(separator: "/")
    var variables: [String: Any] = ["owner": String(parts[0]), "name": String(parts[1])]
    var definitions = ""
    var selection = ""
    for (index, id) in ids.enumerated() {
      variables["n\(index)"] = id.number
      definitions += ",$n\(index):Int!"
      selection += "p\(index):pullRequest(number:$n\(index)) { \(Self.contexts(after: false)) }\n"
    }
    let input = try JSONSerialization.data(withJSONObject: [
      "query":
        "query($owner:String!,$name:String!\(definitions)){repository(owner:$owner,name:$name){\(selection)}}",
      "variables": variables,
    ])
    let body = try await GitHubService(executor: executor, timeout: timeout).graphQLTransport(
      host: repositoryID.host, input: input)
    guard let repository = try decode(AliasedRepository.self, from: body) else {
      throw GitHubServiceError.repositoryUnresolved
    }
    return repository.pullRequests
  }

  private func finish(
    _ id: GitHubPullRequestID, progress: Progress, started: Date
  ) async throws -> GitHubCheckSummary {
    var progress = progress
    while true {
      let remaining = timeout - Date().timeIntervalSince(started)
      guard remaining > 0 else { throw GitHubServiceError.timeout }
      if let summary = try progress.accept(try await page(id, cursor: progress.cursor, remaining: remaining)) {
        return summary
      }
    }
  }

  private func page(
    _ id: GitHubPullRequestID, cursor: String?, remaining: TimeInterval
  ) async throws -> PullRequestWire? {
    try pullRequest(
      from: try await pageBody(
        id, selection: Self.contexts(after: true),
        forwarded: .checks(number: id.number, cursor: cursor), cursor: cursor,
        remaining: remaining))
  }

  private func pullRequest(from body: Data) throws -> PullRequestWire? {
    guard let repository = try decode(SingleRepository<PullRequestWire>.self, from: body) else {
      throw GitHubServiceError.repositoryUnresolved
    }
    return repository.pullRequest
  }

  private func pageBody(
    _ id: GitHubPullRequestID, selection: String, forwarded: ServerGitHubRead, cursor: String?,
    remaining: TimeInterval
  ) async throws -> Data {
    let service = GitHubService(executor: executor, timeout: timeout)
    var variables: [String: Any] = ["number": id.number]
    if let cursor { variables["cursor"] = cursor }
    let input = try service.graphQLInput(
      repository: id.repositoryID,
      selection: "pullRequest(number:$number) { \(selection) }",
      definitions: ",$number:Int!,$cursor:String", variables: variables)
    if service.forwardedOwner != nil {
      return try await service.readForwarded(forwarded, repository: id.repositoryID)
        .data.graphQLBody()
    }
    return try await GitHubService(executor: executor, timeout: remaining).graphQLTransport(
      host: id.repositoryID.host, input: input)
  }

  private func decode<Value: Decodable>(_ type: Value.Type, from body: Data) throws -> Value? {
    do { return try GitHubParsers.graphQLRepository(type, from: body) } catch {
      throw GitHubServiceError.malformedOutput
    }
  }

  /// Accumulates pages of one pull request, with the checks of gh's latest-run aggregation.
  private struct Progress {
    var cursor: String?
    private var seenCursors = Set<String>()
    private var headOID: String?
    private var mergeState: GitHubPullRequestMergeState?
    private var checks: [Check] = []

    /// The summary once the last page is in; `nil` after a page that has a successor.
    mutating func accept(_ wire: PullRequestWire?) throws -> GitHubCheckSummary? {
      guard let wire else { throw GitHubServiceError.malformedOutput }
      guard let head = try? GitObjectID(wire.headRefOid), headOID == nil || headOID == wire.headRefOid
      else { throw GitHubServiceError.malformedOutput }
      headOID = wire.headRefOid
      mergeState = wire.mergeStateStatus.map(GitHubParsers.mergeState)
      guard let contexts = wire.statusCheckRollup?.contexts else {
        guard cursor == nil else { throw GitHubServiceError.malformedOutput }
        return try GitHubCheckSummary(wireBuckets: [], headObjectID: head, mergeState: mergeState)
      }
      guard contexts.nodes.count <= 100 else { throw GitHubServiceError.malformedOutput }
      checks.append(contentsOf: try contexts.nodes.map(Check.init))
      guard checks.count <= GitHubCheckCounts.maximumCount else {
        throw GitHubServiceError.malformedOutput
      }
      if contexts.pageInfo.hasNextPage {
        guard let next = contexts.pageInfo.endCursor, !next.isEmpty,
          seenCursors.count < 100, seenCursors.insert(next).inserted
        else { throw GitHubServiceError.malformedOutput }
        cursor = next
        return nil
      }
      var seen = Set<String>()
      let latest = checks.sorted { $0.startedAt > $1.startedAt }.filter { check in
        seen.insert(check.key).inserted
      }
      return try GitHubCheckSummary(
        wireBuckets: latest.map(\.bucket), headObjectID: head, mergeState: mergeState,
        attentionChecks: Self.attention(latest))
    }

    private static func attention(_ latest: [Check]) -> [GitHubCheck] {
      let order = GitHubCheck.Outcome.allCases
      return latest.compactMap { check -> (rank: Int, key: String, check: GitHubCheck)? in
        let outcome: GitHubCheck.Outcome
        switch check.bucket {
        case "fail": outcome = .failed
        case "cancel": outcome = .cancelled
        case "pending": outcome = .running
        default: return nil
        }
        return (
          order.firstIndex(of: outcome) ?? order.count, check.key,
          GitHubCheck(
            name: check.name, outcome: outcome,
            startedAt: GitHubParsers.date(check.startedAt), url: check.url.flatMap(URL.init(string:)))
        )
      }
      // The key settles checks that share a name across workflows.
      .sorted { ($0.rank, $0.check.name, $0.key) < ($1.rank, $1.check.name, $1.key) }
      .map(\.check)
    }
  }

  private struct Check {
    let key: String
    let name: String
    let startedAt: String
    let bucket: String
    let url: String?

    init(_ row: Row) throws {
      let state: String
      if row.typeName == "StatusContext" {
        guard let context = row.context, let value = row.state else {
          throw GitHubServiceError.malformedOutput
        }
        key = "status:\(context)"
        self.name = context
        startedAt = ""
        url = row.targetUrl
        state = value
      } else if row.typeName == "CheckRun" {
        guard let name = row.name, let status = row.status else {
          throw GitHubServiceError.malformedOutput
        }
        let run = row.checkSuite?.workflowRun
        key = "check:\(name)/\(run?.workflow?.name ?? "")/\(run?.event ?? "")"
        self.name = name
        startedAt = row.startedAt ?? ""
        url = row.detailsUrl
        state = status == "COMPLETED" ? row.conclusion ?? "UNKNOWN" : status
      } else {
        throw GitHubServiceError.malformedOutput
      }
      switch state {
      case "SUCCESS": bucket = "pass"
      case "SKIPPED", "NEUTRAL": bucket = "skipping"
      case "ERROR", "FAILURE", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE": bucket = "fail"
      case "CANCELLED": bucket = "cancel"
      default: bucket = "pending"
      }
    }
  }

  private struct SingleRepository<PullRequest: Decodable>: Decodable {
    let pullRequest: PullRequest?
  }

  /// What the status detail reads beside the checks.
  private struct StatusWire: Decodable {
    struct Requests: Decodable {
      struct Node: Decodable {
        struct Reviewer: Decodable {
          let typeName: String
          let login: String?
          let avatarUrl: String?
          let name: String?

          private enum CodingKeys: String, CodingKey {
            case typeName = "__typename"
            case login, avatarUrl, name
          }
        }
        let requestedReviewer: Reviewer?
      }
      let nodes: [Node?]?
    }
    struct Comments: Decodable { let totalCount: Int }
    let latestOpinionatedReviews: GitHubReviewConnectionWire?
    let reviewRequests: Requests?
    let comments: Comments

    func detail(checks: GitHubCheckSummary) -> GitHubPullRequestStatusDetail {
      GitHubPullRequestStatusDetail(
        checks: checks,
        reviews: latestOpinionatedReviews?.reviews(includesAvatars: true) ?? [],
        requestedReviewers: (reviewRequests?.nodes ?? []).compactMap { node in
          guard let node else { return nil }
          guard let reviewer = node.requestedReviewer else { return .unnamed }
          if let login = reviewer.login {
            return .user(
              GitHubAuthor(
                login: login, avatarURL: reviewer.avatarUrl.flatMap(URL.init(string:))))
          }
          if reviewer.typeName == "Team", let name = reviewer.name { return .team(name) }
          return .unnamed
        },
        commentCount: comments.totalCount)
    }
  }

  /// The owner's answer: each requested number, with `null` where the pull request is unreadable.
  private struct ForwardedBatch: Decodable { let pullRequests: [String: PullRequestWire?] }

  /// Aliases `p0`, `p1`, … hold the pull requests of one batch, `nil` where one is missing.
  private struct AliasedRepository: Decodable {
    let pullRequests: [String: PullRequestWire?]
    init(from decoder: Decoder) throws {
      pullRequests = try decoder.singleValueContainer().decode([String: PullRequestWire?].self)
    }
  }

  struct PullRequestWire: Decodable {
    struct Rollup: Decodable {
      struct Contexts: Decodable {
        struct PageInfo: Decodable {
          let hasNextPage: Bool
          let endCursor: String?
        }
        let pageInfo: PageInfo
        let nodes: [Row]
      }
      let contexts: Contexts
    }
    let headRefOid: String
    let mergeStateStatus: String?
    let statusCheckRollup: Rollup?
  }

  struct Row: Decodable {
    struct Suite: Decodable {
      struct Run: Decodable {
        struct Workflow: Decodable { let name: String? }
        let event: String?
        let workflow: Workflow?
      }
      let workflowRun: Run?
    }
    let typeName: String
    let name: String?
    let status: String?
    let conclusion: String?
    let startedAt: String?
    let checkSuite: Suite?
    let context: String?
    let state: String?
    let detailsUrl: String?
    let targetUrl: String?

    private enum CodingKeys: String, CodingKey {
      case typeName = "__typename"
      case name, status, conclusion, startedAt, checkSuite, context, state, detailsUrl, targetUrl
    }
  }
}
