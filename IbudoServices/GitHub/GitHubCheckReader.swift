import Foundation
import IbudoCore

struct GitHubCheckReader: Sendable {
  let executor: any GitHubHTTPExecuting
  let timeout: TimeInterval

  func read(_ id: GitHubPullRequestID) async throws -> GitHubCheckSummary {
    let service = GitHubService(executor: executor, timeout: timeout)
    var cursor: String?
    var seenCursors = Set<String>()
    var headOID: String?
    var checks: [Check] = []
    let started = Date()
    repeat {
      let remaining = timeout - Date().timeIntervalSince(started)
      guard remaining > 0 else { throw GitHubServiceError.timeout }
      var variables: [String: Any] = ["number": id.number]
      if let cursor { variables["cursor"] = cursor }
      let input = try service.graphQLInput(
        repository: id.repositoryID,
        selection: """
          pullRequest(number:$number) { commits(last:1) { nodes { commit { oid statusCheckRollup {
            contexts(first:100,after:$cursor) { pageInfo { hasNextPage endCursor } nodes {
              __typename
              ... on CheckRun { name status conclusion startedAt checkSuite { workflowRun { event workflow { name } } } }
              ... on StatusContext { context state }
            } }
          } } } } }
          """, definitions: ",$number:Int!,$cursor:String", variables: variables)
      let body: Data
      if service.forwardedOwner != nil {
        body = try await service.readForwarded(
          .checks(number: id.number, cursor: cursor), repository: id.repositoryID)
          .data.graphQLBody()
      } else {
        body = try await GitHubService(executor: executor, timeout: remaining).graphQL(
          host: id.repositoryID.host, input: input)
      }
      let repository = try service.graphQLRepository(body)
      guard let pr = repository["pullRequest"] as? [String: Any],
        let commits = pr["commits"] as? [String: Any],
        let nodes = commits["nodes"] as? [[String: Any]],
        nodes.count == 1, let commit = nodes[0]["commit"] as? [String: Any]
      else { throw GitHubServiceError.malformedOutput }
      guard let oid = commit["oid"] as? String, (try? GitObjectID(oid)) != nil,
        headOID == nil || headOID == oid
      else { throw GitHubServiceError.malformedOutput }
      headOID = oid
      if commit["statusCheckRollup"] is NSNull {
        guard cursor == nil else { throw GitHubServiceError.malformedOutput }
        return try GitHubCheckSummary(wireBuckets: [])
      }
      guard let rollup = commit["statusCheckRollup"] as? [String: Any],
        let contexts = rollup["contexts"] as? [String: Any],
        let rows = contexts["nodes"] as? [[String: Any]], rows.count <= 100,
        let pageInfo = contexts["pageInfo"] as? [String: Any],
        let more = pageInfo["hasNextPage"] as? Bool
      else { throw GitHubServiceError.malformedOutput }
      checks.append(contentsOf: try rows.map(Check.init))
      guard checks.count <= GitHubCheckCounts.maximumCount else {
        throw GitHubServiceError.malformedOutput
      }
      if more {
        guard let next = pageInfo["endCursor"] as? String, !next.isEmpty,
          seenCursors.count < 100, seenCursors.insert(next).inserted
        else { throw GitHubServiceError.malformedOutput }
        cursor = next
      } else {
        cursor = nil
      }
    } while cursor != nil
    // GitHub can return several runs for a job. Match gh's latest-run aggregation.
    var seen = Set<String>()
    let buckets = checks.sorted { $0.startedAt > $1.startedAt }.compactMap { check in
      seen.insert(check.key).inserted ? check.bucket : nil
    }
    return try GitHubCheckSummary(wireBuckets: buckets)
  }

  private struct Check {
    let key: String
    let startedAt: String
    let bucket: String

    init(_ row: [String: Any]) throws {
      let state: String
      if row["__typename"] as? String == "StatusContext" {
        guard let context = row["context"] as? String, let value = row["state"] as? String
        else { throw GitHubServiceError.malformedOutput }
        key = "status:\(context)"
        startedAt = ""
        state = value
      } else if row["__typename"] as? String == "CheckRun" {
        guard let name = row["name"] as? String, let status = row["status"] as? String
        else { throw GitHubServiceError.malformedOutput }
        let suite = row["checkSuite"] as? [String: Any]
        let run = suite?["workflowRun"] as? [String: Any]
        let workflow = run?["workflow"] as? [String: Any]
        key =
          "check:\(name)/\(workflow?["name"] as? String ?? "")/\(run?["event"] as? String ?? "")"
        startedAt = row["startedAt"] as? String ?? ""
        state = status == "COMPLETED" ? row["conclusion"] as? String ?? "UNKNOWN" : status
      } else {
        throw GitHubServiceError.malformedOutput
      }
      switch state {
      case "SUCCESS": bucket = "pass"
      case "SKIPPED", "NEUTRAL": bucket = "skipping"
      case "ERROR", "FAILURE", "TIMED_OUT", "ACTION_REQUIRED": bucket = "fail"
      case "CANCELLED": bucket = "cancel"
      default: bucket = "pending"
      }
    }
  }
}
