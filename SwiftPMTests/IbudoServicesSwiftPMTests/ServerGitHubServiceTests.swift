import Foundation
import IbudoCore
import Testing

@testable import IbudoServices

struct ServerGitHubServiceTests {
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
  let dropBegin: Bool
  let loseFirstReceipt: Bool
  let runningBegin: Bool
  let unknownOperationAfterReceiptFailures: Int?
  private var receiptLookups = 0
  private var restartBeforeBegin: Bool
  private var epoch = "epoch"
  private(set) var rejectedOperations: [String] = []
  private(set) var operations: [String] = []

  init(
    journal: Bool = true, dropBegin: Bool = true, restartBeforeBegin: Bool = false,
    loseFirstReceipt: Bool = false, runningBegin: Bool = false,
    unknownOperationAfterReceiptFailures: Int? = nil
  ) {
    self.journal = journal
    self.dropBegin = dropBegin
    self.loseFirstReceipt = loseFirstReceipt
    self.runningBegin = runningBegin
    self.unknownOperationAfterReceiptFailures = unknownOperationAfterReceiptFailures
    self.restartBeforeBegin = restartBeforeBegin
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
      return try JSONSerialization.data(withJSONObject: [
        "type": "service",
        "service": [
          "version": 1, "id": try #require(service["id"]),
          "identity": ["serverID": "owner", "epoch": epoch], "revision": 0,
          "error": ["code": "stale_identity", "message": "restarted", "phase": "before_execution"],
        ],
      ])
    }
    let identity = ["serverID": "owner", "epoch": epoch]
    let result: [String: Any]
    if method == "server.info" {
      result = [
        "hostname": "test", "home": "/home", "os": "darwin",
        "directOwnerGUI": true, "serverOwnedStorage": true,
        "methods": ["github.pr.current"]
          + (journal
            ? [
              "github.mutation.begin", "github.mutation.progress", "github.mutation.complete",
              "github.mutation.listUnfinished", "github.mutation.recover",
            ] : [])
          ,
      ]
    } else {
      #expect(service["identity"] as? [String: String] == identity)
      #expect(payload["root"] as? String == "/repo")
      #expect(payload["repository"] as? String == (epoch == "epoch" ? "binding" : "rebound"))
      let operation = payload["operationID"] as? String ?? ""
      operations.append("\(method):\(operation)")
      switch method {
      case "github.mutation.begin":
        if dropBegin && (!loseFirstReceipt || operations.count == 1) {
          throw ServerServiceError.disconnected
        }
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
        result = [
          "operationID": operation, "kind": kind, "phase": "finished", "revision": 2,
          "running": runningBegin, "published": kind == "create", "cleanupCompleted": 0,
          "result": runningBegin ? NSNull() : receipt as Any,
        ]
      case "github.mutation.complete":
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
        if loseFirstReceipt || runningBegin { throw ServerServiceError.disconnected }
        result = [
          "operationID": operation, "kind": "close", "phase": "finished", "revision": 2,
          "running": false, "published": false, "cleanupCompleted": 0,
          "result": ["outcome": "applied", "pullRequestNumber": 7],
        ]
      case "github.pr.current":
        result = [
          "repository": ["host": "github.com", "nameWithOwner": "owner/repo"], "data": NSNull(),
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
