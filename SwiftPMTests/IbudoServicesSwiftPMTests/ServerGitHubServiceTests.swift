import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerGitHubServiceTests {
  @Test(arguments: [
    ("push_failed", "pre-receive hook declined", "The branch could not be pushed: pre-receive hook declined."),
    ("push_failed", nil, "The branch could not be pushed."),
    ("behind_upstream", nil, "The branch is behind its upstream. Pull first."),
    ("push_address", nil, "The remote pushes to another address. Push the branch to GitHub first."),
    ("transport", nil, "Could not read the latest state from GitHub, so nothing was changed."),
    ("github_rejected", "Validation failed", nil),
  ] as [(String, String?, String?)])
  func aRefusalBeforeGitHubIsAskedSaysWhy(failure: String, message: String?, expected: String?) throws {
    #expect(try refusal(failure, message, published: false) == expected)
  }

  @Test
  func aPushedBranchIsReportedInsteadOfTheRefusal() throws {
    #expect(try refusal("stale_context", nil, published: true) == nil)
  }

  private func refusal(_ failure: String, _ message: String?, published: Bool) throws -> String? {
    var result: [String: Any] = ["outcome": "not_applied", "failure": failure]
    result["message"] = message
    let status = try JSONDecoder().decode(
      ServerGitHubMutationStatus.self,
      from: JSONSerialization.data(withJSONObject: [
        "operationID": "create", "kind": "create", "phase": "finished", "revision": 2,
        "running": false, "published": published, "cleanupCompleted": 0, "result": result,
      ]))
    return status.serverRefusal
  }

  @Test
  func aReplacedOwnerRefusesAForwardedBindingBeforeRunningTheRead() async throws {
    let transport = GitHubOwnerStub(journal: false)
    let client = ServerServiceClient(transport: transport)
    let handshake = try await client.handshake()
    let forwarded = try ServerGitHubService.forwarded(
      client: client, handshake: handshake,
      binding: .init(
        identity: handshake.cursor.identity, repository: .init(root: "/repo", token: "binding")))
    await transport.restart()
    await #expect(throws: ServerServiceError.staleIdentity) {
      let _: ServerGitHubReadResult<String?> = try await forwarded.read(.current)
    }
    #expect(await transport.operations.isEmpty)
    let reconnected = try await client.handshake()
    let owner = try ServerGitHubService.forwarded(
      client: client, handshake: reconnected,
      binding: .init(
        identity: reconnected.cursor.identity, repository: .init(root: "/repo", token: "rebound")))
    let current: ServerGitHubReadResult<String?> = try await owner.read(.current)
    #expect(current.data == nil)
    #expect(await transport.operations == ["github.pr.current:"])
  }

  @Test
  func twoAppsObserveTheSameOwnerOperationWithoutResubmitting() async throws {
    let transport = GitHubOwnerStub(dropBegin: false, runningBegin: true)
    let local = try await makeGitHubOwnerService(transport)
    let client = ServerServiceClient(transport: transport)
    let handshake = try await client.handshake()
    let forwarded = try ServerGitHubService.forwarded(
      client: client, handshake: handshake,
      binding: .init(
        identity: handshake.cursor.identity, repository: .init(root: "/repo", token: "binding")))
    let operationID = "shared-close"
    let status = try await forwarded.begin(
      .close(number: 7, .init(
        baseRef: "refs/heads/main", headRepository: "owner/repo",
        head: .init(fullRef: "refs/heads/topic", objectID: String(repeating: "a", count: 40)))),
      repository: GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo"),
      operationID: operationID)
    #expect(status.running)
    #expect(try await local.listUnfinished().map(\.operationID) == [operationID])
    #expect(try await forwarded.listUnfinished().map(\.operationID) == [operationID])
    await transport.finishOperation()
    #expect(try await local.complete(operationID).result?.outcome == .applied)
    #expect(try await forwarded.complete(operationID).result?.outcome == .applied)
    #expect(await transport.operations.filter { $0.hasPrefix("github.mutation.begin") }.count == 1)
  }

  @Test
  func forwardedPeerReadsAndSubmitsThroughPinnedOwner() async throws {
    let transport = GitHubOwnerStub(dropBegin: false, supportsList: true)
    let client = ServerServiceClient(transport: transport)
    let handshake = try await client.handshake()
    let binding = ServerGitRepositoryBinding(
      identity: handshake.cursor.identity, repository: .init(root: "/repo", token: "binding"))
    let owner = try ServerGitHubService.forwarded(
      client: client, handshake: handshake, binding: binding)
    let backend = GitHubRemoteBackend(
      server: ServerGitService(client: client), binding: binding, forwardedGitHub: owner)
    try await GitHubEnvironmentScope.withRepository(binding.repositoryID, backend: backend) {
      let service = GitHubService(executor: RejectUnexpectedGitHubHTTP())
      let repository = try await service.resolveRepository(at: "/repo")
      let query = try GitHubPullRequestListQuery(
        repositoryID: repository.id, selection: .initial, generation: 0)
      let rows = try await service.pullRequests(query)
      #expect(rows.map(\.url.absoluteString) == ["https://github.com/owner/repo/pull/7"])
      #expect(
        rows.first?.author?.avatarURL?.absoluteString == "https://avatars.githubusercontent.com/u/1")
      let branch = GitHubPullRequestListSelection(
        filter: .open,
        currentBranch: try GitHubPullRequestCurrentBranchScope(
          localFullRef: "refs/heads/topic", remoteName: "origin", headFullRef: "refs/heads/topic"))
      let branchRows = try await service.pullRequests(
        GitHubPullRequestListQuery(repositoryID: repository.id, selection: branch, generation: 0))
      #expect(branchRows.map(\.id.number) == [7])
    }
    let avatarService = GitAuthorAvatarService(executor: RejectUnexpectedGitHubHTTP())
    let commitOID = String(repeating: "b", count: 40)
    let prAvatar = GitAuthorAvatarSource.image(
      host: "github.com", url: try #require(URL(string: "https://avatars.githubusercontent.com/u/1")))
    let commitAvatar = GitAuthorAvatarSource.commit(commitOID, email: "owner@example.com")
    let images = await avatarService.images(
      repository: binding.repositoryID, sources: [prAvatar, commitAvatar], backend: backend)
    #expect(images.images[prAvatar] == Data("avatar-bytes".utf8))
    #expect(images.images[commitAvatar] == Data("avatar-bytes".utf8))
    let current: ServerGitHubReadResult<String?> = try await owner.read(.current)
    #expect(current.data == nil)
    let receipt = try await owner.begin(
      .close(number: 7, .init(
        baseRef: "refs/heads/main", headRepository: "owner/repo",
        head: .init(fullRef: "refs/heads/topic", objectID: String(repeating: "a", count: 40)))),
      repository: GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo"),
      operationID: "forwarded-close")
    #expect(receipt.result?.outcome == .applied)
    #expect(await transport.operations == [
      "github.pr.repository:", "github.pr.list:", "github.pr.list:",
      "github.pr.repository:", "github.pr.commitAvatars:", "github.pr.avatar:",
      "github.pr.current:", "github.mutation.begin:forwarded-close",
    ])
    #expect(throws: ServerServiceError.staleIdentity) {
      try ServerGitHubService.forwarded(
        client: client, handshake: handshake,
        binding: .init(
          identity: .init(serverID: "replacement", epoch: "epoch"), repository: binding.repository))
    }
  }

  @Test(arguments: [
    ("repositoryAmbiguous", GitHubServiceError.repositoryAmbiguous),
    ("unsupportedNetworkConfiguration", .unsupportedNetworkConfiguration),
    ("environmentUnavailable", .environmentUnavailable),
    ("timeout", .timeout), ("transport", .unreachable),
    ("authenticationRequired", .authenticationRequired(candidateHost: nil)),
  ])
  func aFailedForwardedReadSaysWhatALocalOneWould(
    code: String, expected: GitHubServiceError
  ) async throws {
    let client = ServerServiceClient(
      transport: GitHubOwnerStub(supportsList: true, readFailure: code))
    let handshake = try await client.handshake()
    let binding = ServerGitRepositoryBinding(
      identity: handshake.cursor.identity, repository: .init(root: "/repo", token: "binding"))
    let backend = GitHubRemoteBackend(
      server: ServerGitService(client: client), binding: binding,
      forwardedGitHub: try ServerGitHubService.forwarded(
        client: client, handshake: handshake, binding: binding))
    await GitHubEnvironmentScope.withRepository(binding.repositoryID, backend: backend) {
      await #expect(throws: expected) {
        try await GitHubService(executor: RejectUnexpectedGitHubHTTP()).resolveRepository(at: "/repo")
      }
    }
  }

  @Test
  func lostBeginChecksTheSameOwnerReceipt() async throws {
    let transport = GitHubOwnerStub()
    let service = try await makeGitHubOwnerService(transport)
    let status = try await service.begin(
      .close(
        number: 7,
        .init(
          baseRef: "refs/heads/main", headRepository: "owner/repo",
          head: .init(fullRef: "refs/heads/topic", objectID: String(repeating: "a", count: 40)))),
      repository: GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo"),
      operationID: "close-7")
    #expect(status.result?.outcome == .applied)
    #expect(
      await transport.operations == [
        "github.mutation.begin:close-7", "github.mutation.complete:close-7",
      ])
  }

  @Test
  func beforeExecutionStaleEpochRebindsBeforeRetryingTheSameID() async throws {
    let transport = GitHubOwnerStub(dropBegin: false, restartBeforeBegin: true)
    let service = try await makeGitHubOwnerService(transport)
    let status = try await service.begin(
      .close(
        number: 7,
        .init(
          baseRef: "refs/heads/main", headRepository: "owner/repo",
          head: .init(fullRef: "refs/heads/topic", objectID: String(repeating: "a", count: 40)))),
      repository: GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo"),
      operationID: "close-7")
    #expect(status.result?.outcome == .applied)
    #expect(await transport.rejectedOperations == ["close-7"])
    #expect(await transport.operations == ["github.mutation.begin:close-7"])
  }

  @Test
  func olderOwnerAllowsReadsAndRefusesWrites() async throws {
    let transport = GitHubOwnerStub(journal: false)
    let service = try await makeGitHubOwnerService(transport)
    let current: ServerGitHubReadResult<String?> = try await service.read(.current)
    #expect(current.data == nil)
    #expect(throws: ServerGitHubService.Failure.upgradeRequired) {
      try service.requireJournal()
    }
    #expect(await transport.operations == ["github.pr.current:"])
  }

}

private struct RejectUnexpectedGitHubHTTP: GitHubHTTPExecuting {
  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    Issue.record("Forwarded reads must use the typed owner client")
    return .init(outcome: .notDispatched, failure: .invalidRequest)
  }
}

func makeGitHubOwnerService(_ transport: GitHubOwnerStub) async throws -> ServerGitHubService {
  let client = ServerServiceClient(transport: transport)
  let handshake = try await client.handshake()
  return ServerGitHubService(
    client: try client.pinLocalOwner(handshake), handshake: handshake,
    binding: .init(
      identity: handshake.cursor.identity, repository: .init(root: "/repo", token: "binding")),
    rebind: { identity in
      .init(identity: identity, repository: .init(root: "/repo", token: "rebound"))
    })
}

actor GitHubOwnerStub: ServerServiceTransport {
  let journal: Bool
  let supportsList: Bool
  let supportsChecks: Bool
  let supportsChecksBatch: Bool
  let dropBegin: Bool
  let loseFirstReceipt: Bool
  let runningBegin: Bool
  let pendingMergeCleanup: Bool
  let refusal: String?
  let readFailure: String?
  let formerName: String?
  let unknownOperationAfterReceiptFailures: Int?
  private var receiptLookups = 0
  private var lastAdmittedOperationID: String?
  private var finishedOperation = false
  private var mergeReceipt: [String: Any]?
  private var beforeBegin: (@Sendable (String) async -> Void)?
  private var beforeRecover: (@Sendable (String) async -> Void)?

  func inspectBegin(_ inspect: @escaping @Sendable (String) async -> Void) {
    beforeBegin = inspect
  }

  func inspectRecover(_ inspect: @escaping @Sendable (String) async -> Void) {
    beforeRecover = inspect
  }

  func finishOperation() { finishedOperation = true }
  func dropCompleteAfterCleanupPending() { dropsAfterCleanupPending = true }
  private var dropsAfterCleanupPending = false
  private var cleanupPendingReplies = 0
  private(set) var droppedCompletes = 0
  func restart() { epoch = "new-epoch" }
  private var restartBeforeBegin: Bool
  private var epoch = "epoch"
  private(set) var rejectedOperations: [String] = []
  private(set) var operations: [String] = []

  init(
    journal: Bool = true, dropBegin: Bool = true, restartBeforeBegin: Bool = false,
    loseFirstReceipt: Bool = false, runningBegin: Bool = false,
    unknownOperationAfterReceiptFailures: Int? = nil, supportsList: Bool = false,
    supportsChecks: Bool = false, supportsChecksBatch: Bool = false,
    pendingMergeCleanup: Bool = false, refusal: String? = nil, readFailure: String? = nil,
    formerName: String? = nil
  ) {
    self.formerName = formerName
    self.refusal = refusal
    self.readFailure = readFailure
    self.journal = journal
    self.supportsList = supportsList
    self.supportsChecks = supportsChecks
    self.supportsChecksBatch = supportsChecksBatch
    self.dropBegin = dropBegin
    self.loseFirstReceipt = loseFirstReceipt
    self.runningBegin = runningBegin
    self.pendingMergeCleanup = pendingMergeCleanup
    self.unknownOperationAfterReceiptFailures = unknownOperationAfterReceiptFailures
    self.restartBeforeBegin = restartBeforeBegin
  }

  private func staleIdentityReply(to service: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": try #require(service["id"]),
        "identity": ["serverID": "owner", "epoch": epoch], "revision": 0,
        "error": ["code": "stale_identity", "message": "restarted", "phase": "before_execution"],
      ],
    ])
  }

  private static func checkPage(
    passing: Int, next: String?, number: Int, name: String = "first"
  ) -> [String: Any] {
    let runs = (0..<passing).map { index -> [String: Any] in
      [
        "__typename": "CheckRun", "name": "\(name)-\(number)-\(index)", "status": "COMPLETED",
        "conclusion": "SUCCESS", "startedAt": "2026-01-01T00:00:00Z",
      ]
    }
    return [
      "headRefOid": String(repeating: "a", count: 40),
      "statusCheckRollup": ["contexts": [
        "pageInfo": ["hasNextPage": next != nil, "endCursor": (next ?? NSNull()) as Any],
        "nodes": runs,
      ]],
    ]
  }

  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data {
    let envelope = try #require(JSONSerialization.jsonObject(with: request) as? [String: Any])
    let service = try #require(envelope["service"] as? [String: Any])
    let payload = try #require(service["payload"] as? [String: Any])
    let method = try #require(service["method"] as? String)
    if restartBeforeBegin, method == "github.mutation.begin" {
      restartBeforeBegin = false
      #expect(service["identity"] as? [String: String] == ["serverID": "owner", "epoch": "epoch"])
      #expect(payload["repository"] as? String == "binding")
      rejectedOperations.append(try #require(payload["operationID"] as? String))
      epoch = "new-epoch"
      return try staleIdentityReply(to: service)
    }
    let identity = ["serverID": "owner", "epoch": epoch]
    // Like the Go server: a request pinned to an earlier epoch is refused before it runs.
    if method != "server.info", service["identity"] as? [String: String] != identity {
      return try staleIdentityReply(to: service)
    }
    let result: [String: Any]
    if method == "server.info" {
      result = [
        "hostname": "test", "home": "/home", "os": "darwin",
        "directOwnerGUI": true, "serverOwnedStorage": true,
        "methods": ["github.pr.current"]
          + (supportsList
            ? [
                "github.pr.repository", "github.pr.list", "github.pr.avatar",
                "github.pr.commitAvatars", "github.pr.head",
              ]
            : [])
          + (supportsChecks ? ["github.pr.checks"] : [])
          + (supportsChecksBatch ? ["github.pr.checksBatch"] : [])
          + (journal
            ? [
              "github.mutation.begin", "github.mutation.progress", "github.mutation.complete",
              "github.mutation.listUnfinished", "github.mutation.recover",
            ] : [])
          ,
      ]
    } else {
      #expect(payload["root"] as? String == "/repo")
      #expect(payload["repository"] as? String == (epoch == "epoch" ? "binding" : "rebound"))
      let operation = payload["operationID"] as? String ?? ""
      operations.append("\(method):\(operation)")
      if let readFailure, method.hasPrefix("github.pr.") {
        return try JSONSerialization.data(withJSONObject: [
          "type": "service",
          "service": [
            "version": 1, "id": try #require(service["id"]), "identity": identity, "revision": 2,
            "error": ["code": readFailure, "message": "Failed"],
          ],
        ])
      }
      switch method {
      case "github.mutation.begin":
        await beforeBegin?(operation)
        if dropBegin && (!loseFirstReceipt || operations.count == 1) {
          throw ServerServiceError.disconnected
        }
        lastAdmittedOperationID = operation
        let kind = try #require(payload["kind"] as? String)
        let input = try #require(payload[kind] as? [String: Any])
        let head = try #require(input["head"] as? [String: String])
        #expect(head["fullRef"]?.hasPrefix("refs/heads/") == true)
        #expect(input["baseRef"] as? String == "refs/heads/main")
        #expect(payload["expectedHost"] as? String == "github.com")
        var receipt: [String: Any] = ["outcome": "applied", "pullRequestNumber": 7]
        switch kind {
        case "create":
          #expect(input["title"] as? String == "Title")
          #expect(input["draft"] as? Bool == true)
          #expect(input["body"] as? String == "Body")
          #expect(input["sourceRef"] as? String == "refs/heads/topic")
          #expect(input["headRemote"] as? String == "team")
          #expect(
            (input["publish"] as? [String: String]) == [
              "plan": "none", "expectedRemoteHead": head["objectID"] ?? "",
            ])
          #expect((input["metadata"] as? [String: [String]])?["labels"] == ["ready"])
          receipt["metadataIncomplete"] = true
        case "merge":
          #expect(input["method"] as? String == "squash")
          #expect(input["mode"] as? String == "immediate")
          #expect(input["deleteRemoteHead"] as? Bool == true)
          receipt["cleanupIncomplete"] = true
          receipt["cleanupIssues"] = [
            [
              "step": "delete_remote_head", "status": "skipped",
              "code": "head_changed", "message": "The head moved.",
            ]
          ]
        default:
          #expect(payload["number"] as? Int == 7)
          if operation == "deleted-head" { #expect(input["headRepository"] == nil) }
        }
        if let refusal { receipt = ["outcome": "not_applied", "failure": refusal] }
        if kind == "merge", pendingMergeCleanup {
          mergeReceipt = receipt
          result = [
            "operationID": operation, "kind": kind, "phase": "dispatch", "revision": 1,
            "running": true, "published": false, "cleanupCompleted": 0,
          ]
          break
        }
        result = [
          "operationID": operation, "kind": kind, "phase": "finished", "revision": 2,
          "running": runningBegin, "published": kind == "create" && refusal == nil, "cleanupCompleted": 0,
          "result": runningBegin ? NSNull() : receipt as Any,
        ]
      case "github.mutation.listUnfinished":
        let unfinished: [[String: Any]]
        if runningBegin, let lastAdmittedOperationID, !finishedOperation {
          unfinished = [[
            "operationID": lastAdmittedOperationID, "kind": "close", "phase": "admitted",
            "revision": 1, "running": true, "published": false, "cleanupCompleted": 0,
          ]]
        } else {
          unfinished = []
        }
        result = ["operations": unfinished]
      case "github.mutation.recover":
        await beforeRecover?(operation)
        result = [
          "operationID": operation, "kind": "close", "phase": "finished", "revision": 2,
          "running": false, "published": false, "cleanupCompleted": 0,
          "result": ["outcome": "applied", "pullRequestNumber": 7],
        ]
      case "github.mutation.complete":
        if let mergeReceipt {
          if dropsAfterCleanupPending, cleanupPendingReplies > 0, droppedCompletes == 0 {
            droppedCompletes += 1
            throw ServerServiceError.disconnected
          }
          if !finishedOperation { cleanupPendingReplies += 1 }
          result = [
            "operationID": operation, "kind": "merge",
            "phase": finishedOperation ? "finished" : "cleanup_pending",
            "revision": finishedOperation ? 3 : 2, "running": !finishedOperation,
            "published": false, "cleanupCompleted": 0,
            "result": finishedOperation ? mergeReceipt as Any : NSNull(),
          ]
          break
        }
        receiptLookups += 1
        if let failures = unknownOperationAfterReceiptFailures {
          guard receiptLookups > failures else { throw ServerServiceError.disconnected }
          return try JSONSerialization.data(withJSONObject: [
            "type": "service",
            "service": [
              "version": 1, "id": try #require(service["id"]), "identity": identity, "revision": 2,
              "error": ["code": "unknown_operation", "message": "Unknown operation"],
            ],
          ])
        }
        if loseFirstReceipt || runningBegin && !finishedOperation { throw ServerServiceError.disconnected }
        result = [
          "operationID": operation, "kind": "close", "phase": "finished", "revision": 2,
          "running": false, "published": false, "cleanupCompleted": 0,
          "result": ["outcome": "applied", "pullRequestNumber": 7],
        ]
      case "github.pr.repository":
        result = [
          "repository": ["host": "github.com", "nameWithOwner": "owner/repo"],
          "renamed": formerName.map { former in
            [[
              "from": ["host": "github.com", "nameWithOwner": former],
              "to": ["host": "github.com", "nameWithOwner": "owner/repo"],
            ]]
          } ?? [],
          "data": ["viewer": ["login": "owner"], "repository": [
            "url": "https://github.com/owner/repo", "defaultBranchRef": ["name": "main"],
            "mergeCommitAllowed": true, "squashMergeAllowed": true, "rebaseMergeAllowed": true,
          ]],
        ]
      case "github.pr.head":
        let headRef = try #require(payload["fullRef"] as? String)
        result = [
          "repository": ["host": "github.com", "nameWithOwner": "owner/repo"], "headRef": headRef,
          "headRepository": ["host": "github.com", "nameWithOwner": "fork-now/repo"],
          "data": ["repository": [
            "owner": ["__typename": "User", "login": "fork-now"], "ref": NSNull(),
          ]],
        ]
      case "github.pr.list":
        // Two pull requests from branches of the same name, one of them in somebody else's fork.
        result = [
          "repository": ["host": "github.com", "nameWithOwner": "owner/repo"],
          "headRef": "refs/heads/topic",
          "headRepository": ["host": "github.com", "nameWithOwner": "owner/repo"],
          "data": ["repository": ["pullRequests": ["nodes":
            (payload["selection"] as? String == "currentBranch"
              ? [(7, "owner/repo"), (8, "stranger/repo")] : [(7, "owner/repo")]).map { number, head in
              [
                "number": number, "title": "Forwarded PR", "state": "OPEN", "isDraft": false,
                "baseRefName": "main", "headRefName": "topic",
                "headRefOid": String(repeating: "a", count: 40),
                "headRepository": ["nameWithOwner": head], "isCrossRepository": head != "owner/repo",
                "mergeable": "MERGEABLE",
                "url": "https://github.com/owner/repo/pull/\(number)",
                "updatedAt": "2026-11-25T08:00:00Z",
                "author": ["login": "owner", "avatarUrl": "https://avatars.githubusercontent.com/u/1"],
              ] as [String: Any]
            }]]],
        ]
      case "github.pr.checks":
        let number = try #require(payload["number"] as? Int)
        result = [
          "repository": ["host": "github.com", "nameWithOwner": "owner/repo"],
          "data": ["repository": [
            "nameWithOwner": "owner/repo",
            "pullRequest": Self.checkPage(
              passing: 1, next: nil, number: number, name: payload["cursor"] == nil ? "first" : "second"),
          ]],
        ]
      case "github.pr.checksBatch":
        let numbers = try #require(payload["numbers"] as? [Int])
        var pullRequests: [String: Any] = [:]
        for number in numbers {
          pullRequests[String(number)] =
            number == 3
            ? NSNull() : Self.checkPage(passing: 1, next: number == 4 ? "page-2" : nil, number: number)
        }
        result = [
          "repository": ["host": "github.com", "nameWithOwner": "owner/repo"],
          "data": ["pullRequests": pullRequests],
        ]
      case "github.pr.current":
        result = [
          "repository": ["host": "github.com", "nameWithOwner": "owner/repo"], "data": NSNull(),
        ]
      case "github.pr.avatar":
        result = [
          "repository": ["host": "github.com", "nameWithOwner": "owner/repo"],
          "data": ["body": Data("avatar-bytes".utf8).base64EncodedString()],
        ]
      case "github.pr.commitAvatars":
        result = [
          "repository": ["host": "github.com", "nameWithOwner": "owner/repo"],
          "data": ["repository": [
            "nameWithOwner": "owner/repo",
            "c0": ["author": ["avatarUrl": "https://avatars.githubusercontent.com/u/1"]],
          ]],
        ]
      default: throw ServerServiceError.unsupported
      }
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service",
      "service": [
        "version": 1, "id": try #require(service["id"]), "identity": identity,
        "revision": 2, "result": result,
      ],
    ])
  }
}
