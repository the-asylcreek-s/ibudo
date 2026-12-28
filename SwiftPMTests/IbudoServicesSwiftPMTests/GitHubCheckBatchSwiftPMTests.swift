import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

@Suite("GitHubCheckBatchSwiftPMTests")
struct GitHubCheckBatchSwiftPMTests {
  private let repository = try! GitHubRepositoryID(host: "github.com", nameWithOwner: "base/repo")

  @Test func thirtyPullRequestsNeedFourRequests() async throws {
    let executor = CheckExecutor()
    let ids = (1...30).map { id($0) }

    let results = await GitHubService(executor: executor).checksBatch(ids)

    #expect(await executor.requests.count == 4)
    #expect(await executor.requests.allSatisfy { $0.queryAliasCount <= GitHubCheckReader.batchSize })
    #expect(results.count == 30)
    for number in 1...30 {
      let summary = try #require(try results[id(number)]?.get())
      #expect(summary.counts.pass == 1)
      #expect(summary.counts.fail == (number % 5 == 0 ? 1 : 0))
    }
  }

  @Test func pagesOnlyForPullRequestsThatReportAnotherPage() async throws {
    let executor = CheckExecutor(pagedNumber: 4)

    let results = await GitHubService(executor: executor).checksBatch((1...8).map { id($0) })

    // One aliased request, then a single follow-up for the paged pull request. Only the
    // follow-up asks for links.
    let requests = await executor.requests
    #expect(requests.count == 2)
    #expect(requests[1].cursor == "page-2")
    #expect(requests.allSatisfy { $0.query.contains("mergeStateStatus") })
    #expect(requests.map { $0.query.contains("detailsUrl") } == [false, true])
    let paged = try #require(try results[id(4)]?.get())
    #expect(paged.counts.pass == 2)
    #expect(try #require(try results[id(5)]?.get()).counts.pass == 1)
  }

  @Test func oneUnreadablePullRequestDoesNotFailTheOthers() async throws {
    let executor = CheckExecutor(missingNumber: 3)

    let results = await GitHubService(executor: executor).checksBatch((1...5).map { id($0) })

    for number in [1, 2, 4, 5] { #expect(try results[id(number)]?.get() != nil) }
    let missing = id(3)
    #expect(throws: GitHubServiceError.malformedOutput) { try results[missing]?.get() }
    // One aliased attempt, then each pull request alone.
    #expect(await executor.requests.count == 1 + 5)
  }

  @Test func aSingleRequestFailureFailsOnlyItsChunkWithoutRetrying() async throws {
    let executor = CheckExecutor(failure: .timeout)

    let results = await GitHubService(executor: executor).checksBatch((1...20).map { id($0) })

    #expect(await executor.requests.count == 3)
    #expect(results.count == 20)
    #expect(
      results.values.allSatisfy {
        if case .failure(let error) = $0 { return error as? GitHubServiceError == .timeout }
        return false
      })
  }

  @Test func concurrencyStaysWithinFour() async throws {
    let executor = CheckExecutor(delay: .milliseconds(30))

    _ = await GitHubService(executor: executor).checksBatch((1...120).map { id($0) })

    #expect(await executor.requests.count == 15)
    #expect(await executor.peak == GitHubCheckReader.batchConcurrency)
  }

  private func id(_ number: Int) -> GitHubPullRequestID {
    try! GitHubPullRequestID(repositoryID: repository, number: number)
  }
}

private struct RecordedCheckRequest: Sendable {
  let query: String
  let queryAliasCount: Int
  let cursor: String?
}

private actor CheckExecutor: GitHubHTTPExecuting {
  private(set) var requests: [RecordedCheckRequest] = []
  private(set) var peak = 0
  private var inFlight = 0
  let pagedNumber: Int?
  let missingNumber: Int?
  let failure: GitHubHTTPFailure?
  let delay: Duration?

  init(
    pagedNumber: Int? = nil, missingNumber: Int? = nil, failure: GitHubHTTPFailure? = nil,
    delay: Duration? = nil
  ) {
    self.pagedNumber = pagedNumber
    self.missingNumber = missingNumber
    self.failure = failure
    self.delay = delay
  }

  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    guard
      let object = try? JSONSerialization.jsonObject(with: request.body ?? Data())
        as? [String: Any],
      let query = object["query"] as? String, let variables = object["variables"] as? [String: Any]
    else { return GitHubHTTPResult(failure: .invalidRequest) }
    requests.append(
      RecordedCheckRequest(
        query: query,
        queryAliasCount: query.components(separatedBy: "pullRequest(number:").count - 1,
        cursor: variables["cursor"] as? String))
    inFlight += 1
    peak = max(peak, inFlight)
    if let delay { try? await Task.sleep(for: delay) }
    inFlight -= 1
    if let failure { return GitHubHTTPResult(outcome: .uncertain, failure: failure) }

    let numbers = variables.compactMap { key, value -> (String, Int)? in
      let index = String(key.dropFirst())
      guard key.hasPrefix("n"), Int(index) != nil, let number = value as? Int else { return nil }
      return (index, number)
    }
    var repository: [String: Any] = [:]
    if numbers.isEmpty, let number = variables["number"] as? Int {
      if number == missingNumber {
        return response(["errors": [["type": "NOT_FOUND"]], "data": ["repository": ["pullRequest": NSNull()]]])
      }
      return response(["data": ["repository": ["pullRequest": pullRequest(number, cursor: variables["cursor"] as? String)]]])
    }
    for (index, number) in numbers {
      if number == missingNumber {
        return response(["errors": [["type": "NOT_FOUND"]], "data": ["repository": ["p\(index)": NSNull()]]])
      }
      repository["p\(index)"] = pullRequest(number, cursor: nil)
    }
    return response(["data": ["repository": repository]])
  }

  private func pullRequest(_ number: Int, cursor: String?) -> [String: Any] {
    var nodes: [[String: Any]] = []
    var hasNext = false
    if number == pagedNumber, cursor != nil {
      nodes = [run("second-\(number)", "SUCCESS")]
    } else {
      nodes = [run("first-\(number)", "SUCCESS")]
      if number % 5 == 0 { nodes.append(run("lint-\(number)", "FAILURE")) }
      hasNext = number == pagedNumber
    }
    return [
      "headRefOid": String(repeating: "a", count: 40),
      "statusCheckRollup": [
        "contexts": [
          "pageInfo": ["hasNextPage": hasNext, "endCursor": (hasNext ? "page-2" : NSNull()) as Any],
          "nodes": nodes,
        ]
      ],
    ]
  }

  private func run(_ name: String, _ conclusion: String) -> [String: Any] {
    [
      "__typename": "CheckRun", "name": name, "status": "COMPLETED", "conclusion": conclusion,
      "startedAt": "2026-01-01T00:00:00Z",
    ]
  }

  private func response(_ object: [String: Any]) -> GitHubHTTPResult {
    GitHubHTTPResult(body: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), statusCode: 200)
  }
}
