import Foundation
import IbudoCore
import IbudoServices
import XCTest

actor GitOwnerFixture: ServerServiceTransport {
  private let identity: ServerIdentity
  private let file: String
  private let session: SessionPersistenceTransport?
  private var pages: [String: Data] = [:]
  private var pauseStatus = false
  private var suspendedStatus: CheckedContinuation<Void, Never>?
  private var delayedStatusID: String?
  private var acknowledgedStatus = false
  private(set) var gitRequests = 0
  private(set) var stagedPaths: [String] = []
  private(set) var leaseReleases = 0
  private var waitingWatch = false
  private var cancelledWatch = false
  private(set) var discoveryPaths: [String] = []
  private let root = "/repo"
  private let oid = String(repeating: "a", count: 40)

  init(identity: ServerIdentity, file: String, session: SessionPersistenceTransport? = nil) {
    self.identity = identity
    self.file = file
    self.session = session
  }

  func pauseNextStatus() { pauseStatus = true }

  func waitForPausedStatus() async throws {
    try await wait { suspendedStatus != nil }
  }

  func resumeStatus() {
    suspendedStatus?.resume()
    suspendedStatus = nil
  }

  func waitForStatusAcknowledgement() async throws {
    try await wait { acknowledgedStatus }
  }

  func waitForStageAndLeaseRelease() async throws {
    try await wait { !stagedPaths.isEmpty && leaseReleases > 0 }
  }

  func waitForWatch() async throws {
    try await wait { waitingWatch }
  }

  func waitForWatchCancellation() async throws {
    try await wait { cancelledWatch }
  }

  private func wait(_ predicate: () -> Bool) async throws {
    for _ in 0..<100 {
      if predicate() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw ServerServiceError.timeout
  }

  func exchange(_ data: Data, timeout: TimeInterval) async throws -> Data {
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let frame = try XCTUnwrap(object["service"] as? [String: Any])
    let method = try XCTUnwrap(frame["method"] as? String)
    if method.hasPrefix("session.exchange."), let session {
      return try await session.exchange(data, timeout: timeout)
    }
    let payload = try XCTUnwrap(frame["payload"] as? [String: Any])
    if method.hasPrefix("git.") {
      gitRequests += 1
      XCTAssertEqual(
        frame["identity"] as? [String: String],
        ["serverID": identity.serverID, "epoch": identity.epoch])
    }
    let result: [String: Any]
    switch method {
    case "server.info":
      result = [
        "hostname": identity.serverID, "home": "/fixture/home", "os": "darwin",
        "methods": Array(ServerSessionService.methods) + [
          "git.command.start", "git.command.status", "git.command.input", "git.command.page",
          "git.command.cancel", "git.command.ack", "git.lease.acquire", "git.lease.renew",
          "git.lease.release", "git.watch",
        ],
        "hostDefaults": true,
      ]
    case "git.command.start":
      result = try await start(payload)
    case "git.command.page":
      let id = try XCTUnwrap(payload["id"] as? String)
      result = ["data": try XCTUnwrap(pages[id]).base64EncodedString()]
    case "git.command.ack":
      let id = try XCTUnwrap(payload["id"] as? String)
      pages[id] = nil
      if id == delayedStatusID { acknowledgedStatus = true }
      result = [:]
    case "git.lease.acquire", "git.lease.renew":
      XCTAssertEqual(payload["root"] as? String, root)
      result = ["lease": identity.serverID + "-lease"]
    case "git.command.cancel":
      if payload["id"] as? String == delayedStatusID { acknowledgedStatus = true }
      result = [:]
    case "git.lease.release":
      XCTAssertEqual(payload["lease"] as? String, identity.serverID + "-lease")
      leaseReleases += 1
      result = [:]
    case "git.watch":
      if (payload["after"] as? [Int])?.isEmpty == false {
        waitingWatch = true
        do {
          try await Task.sleep(for: .seconds(30))
        } catch {
          cancelledWatch = true
          throw error
        }
      }
      result = ["after": [1], "changed": false, "droppedDetail": false]
    default:
      throw ServerServiceError.unsupported
    }
    return try JSONSerialization.data(withJSONObject: [
      "type": "service", "service": [
        "version": 1, "id": try XCTUnwrap(frame["id"] as? String), "revision": 1,
        "identity": ["serverID": identity.serverID, "epoch": identity.epoch], "result": result,
      ],
    ])
  }

  private func start(_ payload: [String: Any]) async throws -> [String: Any] {
    let request = try XCTUnwrap(payload["request"] as? [String: Any])
    let id = try XCTUnwrap(payload["id"] as? String)
    let args = request["arguments"] as? [String] ?? []
    let verb = args.first(where: { $0 != "--literal-pathspecs" })
    var result: [String: Any] = [
      "exitCode": 0, "didStart": true, "timedOut": false, "cancelled": false,
      "stdoutTruncated": false, "stderrTruncated": false,
    ]
    var output = ""
    if request["method"] as? String == "git.discover" {
      let cwd = try XCTUnwrap(request["cwd"] as? String)
      discoveryPaths.append(cwd)
      result["repositories"] = cwd == root || cwd == root + "/owner-subdir"
        ? [["root": root, "token": identity.serverID + "-repo"]] : []
    } else {
      XCTAssertEqual(request["root"] as? String, root)
      XCTAssertEqual(request["repository"] as? String, identity.serverID + "-repo")
      switch verb {
      case "status":
        let xy = stagedPaths.isEmpty ? ".M" : "M."
        output = "# branch.oid \(oid)\0# branch.head main\0"
          + "1 \(xy) N... 100644 100644 100644 \(oid) \(oid) \(file)\0"
        if pauseStatus {
          pauseStatus = false
          delayedStatusID = id
          await withCheckedContinuation { suspendedStatus = $0 }
        }
      case "add":
        XCTAssertEqual(payload["lease"] as? String, identity.serverID + "-lease")
        stagedPaths.append(try XCTUnwrap(args.last))
      case "diff":
        if args.contains("--numstat") {
          output = "1\t1\t\(file)\0"
        } else {
          output = """
            diff --git a/\(file) b/\(file)
            --- a/\(file)
            +++ b/\(file)
            @@ -1 +1 @@
            -before
            +only-on-\(identity.serverID)

            """
        }
      case "symbolic-ref":
        output = args.contains("--short") ? "main\n" : "refs/heads/main\n"
      case "rev-parse":
        if args.contains("--show-toplevel") { output = root + "\n" }
        else if args.contains("--git-path"), let component = args.last {
          output = root + "/.git/" + component + "\n"
        } else if args.contains("--absolute-git-dir") || args.contains("--git-common-dir") {
          output = root + "/.git\n"
        } else {
          output = oid + "\n"
        }
      case "rev-list": output = "0\t0\n"
      default: break
      }
    }
    let stdout = Data(output.utf8)
    if !stdout.isEmpty { pages[id] = stdout }
    return [
      "state": "completed", "didStart": true, "result": result,
      "stdoutBytes": stdout.count, "stderrBytes": 0, "dataBytes": 0,
    ]
  }
}
