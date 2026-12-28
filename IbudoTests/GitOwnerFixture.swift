import Foundation
import IbudoCore
import IbudoServices
import XCTest

actor GitOwnerFixture: ServerServiceTransport {
  private let identity: ServerIdentity
  private var file: String
  private var branchName = "main"
  private var paletteBranch: String?
  private var hasPublishedBranch = false

  func setPaletteBranch(_ branch: String) { paletteBranch = branch }
  func publishTrackingBranch() { hasPublishedBranch = true }
  private var staged = false
  private var watchRevision = 1
  private var pauseStage = false
  private var suspendedStage: CheckedContinuation<Void, Never>?
  private(set) var commandCancels = 0
  let session: SessionPersistenceTransport?
  private let advertisesGit: Bool
  private let previewText: String?
  private let githubMethods: Set<String>
  private var requireConcurrentHTTP = false
  private(set) var githubRequests: [String] = []
  private(set) var githubCloseOperations: [String] = []
  private var closedPullRequest = false
  private(set) var githubCreateOperations: [String] = []
  private var createRemoteURL: String?
  private var recoveryPending = false
  private(set) var recoveryRunning = false

  func configureCreateRemote(_ url: String) { createRemoteURL = url }
  func requireConcurrentGitHubHTTP() { requireConcurrentHTTP = true }
  func seedRecovery() { recoveryPending = true }
  func finishRecovery() { recoveryPending = false }
  private(set) var composerAdds: [ServerComposerComment] = []
  /// Each entry is `[commentID, commentText]`.
  private(set) var composerUpdates: [[String]] = []
  private(set) var fileRequests: [String] = []
  private var pages: [String: Data] = [:]
  private var pauseStatus = false
  private var pausedRef: String?
  private var suspendedRefRead: CheckedContinuation<Void, Never>?
  private var pauseDiscovery = false
  private var suspendedDiscovery: CheckedContinuation<Void, Never>?
  private var suspendedStatus: CheckedContinuation<Void, Never>?
  private var delayedStatusID: String?
  private var acknowledgedStatus = false
  private(set) var gitRequests = 0
  /// Arguments of every repository Git command, in arrival order. Background refreshes also land
  /// here, so assert on `mutatingGitCommands` or `patchDiffCount` rather than on `gitRequests`.
  private(set) var gitCommands: [[String]] = []
  private(set) var stagedPaths: [String] = []
  private(set) var renamedBranches: [String] = []
  private(set) var stashAttempts = 0
  private(set) var leaseAcquires = 0
  private(set) var leaseReleases = 0
  private var waitingWatch = false
  private var cancelledWatch = false
  private(set) var discoveryPaths: [String] = []
  private let root = "/repo"
  private let ssh: ServerSSHGitConnection?
  private let oid = String(repeating: "a", count: 40)

  init(
    identity: ServerIdentity, file: String, session: SessionPersistenceTransport? = nil,
    advertisesGit: Bool = true, previewText: String? = nil, githubMethods: Set<String> = [],
    ssh: ServerSSHGitConnection? = nil
  ) {
    self.identity = identity
    self.file = file
    self.session = session
    self.advertisesGit = advertisesGit
    self.previewText = previewText
    self.githubMethods = githubMethods
    self.ssh = ssh
  }

  private static let mutatingVerbs: Set<String> = [
    "add", "restore", "reset", "commit", "checkout", "switch", "push", "pull", "merge", "rebase",
    "cherry-pick", "rm", "clean", "apply",
  ]

  var mutatingGitCommands: [[String]] {
    gitCommands.filter { command in
      guard let verb = command.first else { return false }
      return Self.mutatingVerbs.contains(verb)
        || (verb == "stash" && command.contains("push"))
        || (verb == "branch" && command.contains("--move"))
    }
  }

  /// Rendered patch diffs only; background refreshes read `diff --numstat`, never `--unified`.
  var patchDiffCount: Int {
    gitCommands.filter { $0.first == "diff" && $0.contains { $0.hasPrefix("--unified=") } }.count
  }

  func changeFile(to file: String) {
    self.file = file
    staged = false
    watchRevision += 1
  }

  func pauseNextStage() { pauseStage = true }

  func waitForPausedStage() async throws {
    try await wait { suspendedStage != nil }
  }

  func resumeStage() {
    suspendedStage?.resume()
    suspendedStage = nil
  }

  /// `refs/heads` is the branch list; a full ref is one branch.
  func pauseNextRead(of ref: String) { pausedRef = ref }

  func waitForPausedRefRead() async throws {
    try await wait { suspendedRefRead != nil }
  }

  func resumeRefRead() {
    suspendedRefRead?.resume()
    suspendedRefRead = nil
  }

  func pauseNextStatus() { pauseStatus = true }

  func waitForPausedStatus() async throws {
    try await wait { suspendedStatus != nil }
  }

  func resumeStatus() {
    suspendedStatus?.resume()
    suspendedStatus = nil
  }

  func pauseNextDiscovery() { pauseDiscovery = true }

  func waitForPausedDiscovery() async throws {
    try await wait { suspendedDiscovery != nil }
  }

  func resumeDiscovery() {
    suspendedDiscovery?.resume()
    suspendedDiscovery = nil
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
    var method = try XCTUnwrap(frame["method"] as? String)
    if method.hasPrefix("session.exchange."), let session {
      return try await session.exchange(data, timeout: timeout)
    }
    var payload = try XCTUnwrap(frame["payload"] as? [String: Any])
    if let ssh, method != "server.info" {
      XCTAssertTrue(method.hasPrefix("ssh.git."))
      XCTAssertEqual(payload["connectionID"] as? String, ssh.resource.connectionID)
      XCTAssertEqual(payload["generation"] as? String, ssh.resource.generation)
      XCTAssertEqual(payload["sessionID"] as? String, ssh.sessionID)
      payload = try XCTUnwrap(payload["operation"] as? [String: Any])
      method = String(method.dropFirst("ssh.".count))
    }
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
        "methods": Array(ServerSessionService.methods) + [ServerSessionStream.method] + (advertisesGit ? [
          "git.command.start", "git.command.status", "git.command.input", "git.command.page",
          "git.command.cancel", "git.command.ack", "git.lease.acquire", "git.lease.renew",
          "git.lease.release", "git.watch",
        ].map { ssh == nil ? $0 : "ssh." + $0 } : []) + ["composer.add", "composer.remove", "composer.update"] + (previewText == nil ? [] : ["files.stat", "files.read"]) + githubMethods.sorted(),
        "hostDefaults": true, "sessionLayoutCleanup": true,
      ]
    case "composer.add":
      XCTAssertEqual(frame["identity"] as? [String: String], ["serverID": identity.serverID, "epoch": identity.epoch])
      XCTAssertEqual(payload["workspaceTabID"] as? String, "tab-a")
      let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(payload["comment"]))
      composerAdds.append(try JSONDecoder().decode(ServerComposerComment.self, from: data))
      result = ["changed": true]
    case "composer.update":
      XCTAssertEqual(payload["workspaceTabID"] as? String, "tab-a")
      composerUpdates.append([
        try XCTUnwrap(payload["commentID"] as? String), try XCTUnwrap(payload["commentText"] as? String),
      ])
      result = ["changed": true]
    case "files.stat", "files.read":
      fileRequests.append(method)
      XCTAssertEqual(
        frame["identity"] as? [String: String],
        ["serverID": identity.serverID, "epoch": identity.epoch])
      XCTAssertEqual(payload["root"] as? String, root)
      XCTAssertEqual(payload["path"] as? String, root + "/" + file)
      let data = Data(try XCTUnwrap(previewText).utf8)
      if method == "files.stat" {
        result = ["kind": "file", "size": data.count]
      } else {
        result = [
          "kind": "file", "size": data.count, "offset": 0, "data": data.base64EncodedString(),
          "revision": "preview", "hasMore": false,
        ]
      }
    case _ where method.hasPrefix("github."):
      XCTAssertEqual(
        frame["identity"] as? [String: String],
        ["serverID": identity.serverID, "epoch": identity.epoch])
      XCTAssertEqual(payload["root"] as? String, root)
      XCTAssertEqual(payload["repository"] as? String, identity.serverID + "-repo")
      githubRequests.append(method)
      result = try githubResponse(method, payload: payload)
    case "git.capabilities":
      result = ["capabilities": ["git.transport"]]
    case "git.command.start":
      result = try await start(payload)
    case "git.command.input":
      result = [:]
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
      if method == "git.lease.acquire" { leaseAcquires += 1 }
      result = ["lease": identity.serverID + "-lease"]
    case "git.command.cancel":
      commandCancels += 1
      if payload["id"] as? String == delayedStatusID { acknowledgedStatus = true }
      result = [:]
    case "git.lease.release":
      XCTAssertEqual(payload["lease"] as? String, identity.serverID + "-lease")
      leaseReleases += 1
      result = [:]
    case "git.watch":
      let after = (payload["after"] as? [Int])?.first
      if let after, after == watchRevision {
        waitingWatch = true
        do {
          let deadline = ContinuousClock.now + .seconds(30)
          while watchRevision == after && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
          }
        } catch {
          cancelledWatch = true
          throw error
        }
      }
      // The fixture cannot name what changed, so a change drops detail as an older server does.
      let changed = after.map { $0 < watchRevision } ?? false
      result = ["after": [watchRevision], "changed": changed, "droppedDetail": changed, "roles": []]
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

  private func githubResponse(_ method: String, payload: [String: Any]) throws -> [String: Any] {
    guard githubMethods.contains(method) else { throw ServerServiceError.unsupported }
    let slug = "\(identity.serverID)/fixture"
    let url = "https://github.com/\(slug)"
    let summary: [String: Any] = [
      "number": 7, "title": "Owner pull request", "state": closedPullRequest ? "CLOSED" : "OPEN",
      "isDraft": false, "baseRefName": "main", "headRefName": "topic", "headRefOid": oid,
      "headRepository": ["nameWithOwner": slug, "url": url], "isCrossRepository": false,
      "mergeable": "MERGEABLE",
      "url": url + "/pull/7", "updatedAt": "2026-11-25T08:00:00Z",
      "author": ["login": "owner", "avatarUrl": "https://avatars.githubusercontent.com/u/1"],
    ]
    let data: Any
    switch method {
    case "github.pr.repository":
      data = ["viewer": ["login": "owner"], "repository": [
        "url": url, "defaultBranchRef": ["name": "main"],
        "mergeCommitAllowed": true, "squashMergeAllowed": true, "rebaseMergeAllowed": true,
      ]]
    case "github.pr.list":
      let rows = closedPullRequest && payload["filter"] as? String == "open" ? [] : [summary]
      data = ["repository": ["pullRequests": ["nodes": rows]]]
    case "github.pr.detail":
      data = ["repository": ["pullRequest": summary]]
    case "github.pr.checks":
      data = [
        "repository": [
          "pullRequest": [
            "headRefOid": oid, "mergeStateStatus": "CLEAN", "statusCheckRollup": NSNull(),
          ]
        ]
      ]
    case "github.pr.statusDetail":
      data = ["repository": ["pullRequest": [
        "headRefOid": oid, "mergeStateStatus": "CLEAN", "statusCheckRollup": NSNull(),
        "comments": ["totalCount": 2],
      ]]]
    case "github.pr.current":
      if hasPublishedBranch {
        return [
          "repository": ["host": "github.com", "nameWithOwner": slug],
          "headRepository": ["host": "github.com", "nameWithOwner": slug],
          "headRef": "refs/heads/topic", "data": summary,
        ]
      }
      data = NSNull()
    case "github.pr.head":
      XCTAssertEqual(payload["remote"] as? String, "origin")
      return [
        "repository": ["host": "github.com", "nameWithOwner": slug],
        "headRepository": ["host": "github.com", "nameWithOwner": slug],
        "headRef": try XCTUnwrap(payload["fullRef"]),
        "data": ["repository": ["owner": ["__typename": "User", "login": identity.serverID],
                                "ref": ["target": ["oid": oid]]]],
      ]
    case "github.mutation.listUnfinished", "github.mutation.recover":
      if method == "github.mutation.recover" { recoveryRunning = recoveryPending }
      let status: [String: Any] = [
        "operationID": "recovery", "kind": "close", "phase": "dispatched", "revision": 2,
        "running": recoveryPending && recoveryRunning, "published": false, "cleanupCompleted": 0,
      ]
      return method == "github.mutation.recover" ? status
        : ["operations": recoveryPending ? [status] : []]

    case "github.mutation.begin":
      let operationID = try XCTUnwrap(payload["operationID"] as? String)
      let kind = try XCTUnwrap(payload["kind"] as? String)
      XCTAssertEqual(payload["expectedRepository"] as? String, slug)
      if kind == "create" {
        let create = try XCTUnwrap(payload["create"] as? [String: Any])
        XCTAssertEqual(create["headRemote"] as? String, "origin")
        XCTAssertEqual(create["headRepository"] as? String, slug)
        XCTAssertEqual(create["sourceRef"] as? String, "refs/heads/topic")
        githubCreateOperations.append(operationID)
      } else {
        XCTAssertEqual(kind, "close")
        XCTAssertEqual(payload["number"] as? Int, 7)
        githubCloseOperations.append(operationID)
        closedPullRequest = true
      }
      return [
        "operationID": operationID, "kind": kind, "phase": "finished", "revision": 2,
        "running": false, "published": false, "cleanupCompleted": 0,
        "result": ["outcome": "applied", "pullRequestNumber": 7],
      ]
    default:
      throw ServerServiceError.unsupported
    }
    return ["repository": ["host": "github.com", "nameWithOwner": slug], "data": data]
  }

  private func start(_ payload: [String: Any]) async throws -> [String: Any] {
    let request = try XCTUnwrap(payload["request"] as? [String: Any])
    let id = try XCTUnwrap(payload["id"] as? String)
    if let method = request["method"] as? String, method.hasPrefix("github.") {
      githubRequests.append(method)
      XCTAssertTrue(githubMethods.isEmpty)
    }
    if !githubMethods.isEmpty {
      XCTAssertNil(request["githubContext"])
    }
    let args = request["arguments"] as? [String] ?? []
    let verb = args.first(where: { $0 != "--literal-pathspecs" })
    var result: [String: Any] = [
      "exitCode": 0, "didStart": true, "timedOut": false, "cancelled": false,
      "stdoutTruncated": false, "stderrTruncated": false,
    ]
    var output = ""
    switch request["method"] as? String {
    case "github.begin":
      result["context"] = "github-context"
    case "github.http":
      if requireConcurrentHTTP {
        do {
          try await wait { githubRequests.filter { $0 == "github.http" }.count >= 2 }
        } catch {
          if githubRequests.filter({ $0 == "github.http" }).count < 2 {
            XCTFail("Both merge sheet reads must reach the server concurrently")
            throw error
          }
        }
      }
      XCTAssertEqual(request["context"] as? String, "github-context")
      if request["semantics"] as? String != "read" {
        XCTAssertEqual(payload["lease"] as? String, identity.serverID + "-lease")
      }
      result["outcome"] = "responseReceived"
      result["statusCode"] = 200
      if request["path"] as? String == "graphql" {
        output = """
          {"data":{"repository":{"pullRequest":{"headRefOid":"\(oid)","mergeStateStatus":"CLEAN","statusCheckRollup":null}}}}
          """
      }
    case "git.discover":
      let cwd = try XCTUnwrap(request["cwd"] as? String)
      discoveryPaths.append(cwd)
      if pauseDiscovery {
        pauseDiscovery = false
        await withCheckedContinuation { suspendedDiscovery = $0 }
      }
      result["repositories"] = cwd == root || cwd == root + "/owner-subdir"
        ? [["root": root, "token": identity.serverID + "-repo"]] : []
    default:
      XCTAssertEqual(request["root"] as? String, root)
      XCTAssertEqual(request["repository"] as? String, identity.serverID + "-repo")
      gitCommands.append(args.filter { $0 != "--literal-pathspecs" })
      if request["githubContext"] != nil {
        XCTAssertEqual(payload["lease"] as? String, identity.serverID + "-lease")
      }
      if verb == "for-each-ref", let pausedRef, args.contains(pausedRef) {
        self.pausedRef = nil
        await withCheckedContinuation { suspendedRefRead = $0 }
      }
      switch verb {
      case "status":
        let xy = staged ? "M." : ".M"
        output = "# branch.oid \(oid)\0# branch.head \(branchName)\0"
        if hasPublishedBranch { output += "# branch.upstream origin/topic\0# branch.ab +0 -0\0" }
        output += "1 \(xy) N... 100644 100644 100644 \(oid) \(oid) \(file)\0"
        if pauseStatus {
          pauseStatus = false
          delayedStatusID = id
          await withCheckedContinuation { suspendedStatus = $0 }
        }
      case "add":
        XCTAssertEqual(payload["lease"] as? String, identity.serverID + "-lease")
        stagedPaths.append(try XCTUnwrap(args.last))
        if pauseStage {
          pauseStage = false
          await withCheckedContinuation { suspendedStage = $0 }
        }
        staged = true
        watchRevision += 1
      case "diff":
        if args.contains("--diff-filter=U") { break }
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
        output = args.contains("--short") ? branchName + "\n" : "refs/heads/\(branchName)\n"
      case "for-each-ref" where args.contains("refs/heads"):
        if let paletteBranch { output = "refs/heads/\(paletteBranch)\0\(oid)\0\0 \0\0\0\0\n" }
        if hasPublishedBranch {
          output += "refs/heads/\(branchName)\0\(oid)\0refs/remotes/origin/topic\0*\0\0\0\0\n"
          output += "refs/remotes/origin/topic\0\(oid)\0\0 \0\0\0\0\n"
        }
      case "for-each-ref" where paletteBranch.map({ args.last == "refs/heads/\($0)" }) == true:
        output = "\(args.last ?? "")\0\(oid)\0\0 \0\0\0\0\n"
      case "for-each-ref" where args.last == "refs/heads/\(branchName)":
        // Must agree with the branch list above, or the current upstream reads as stale.
        output =
          hasPublishedBranch
          ? "refs/heads/\(branchName)\0\(oid)\0refs/remotes/origin/topic\0origin\0refs/heads/topic\0\n"
          : "refs/heads/\(branchName)\0\(oid)\0\0\0\0\n"
      case "check-ref-format":
        output = try XCTUnwrap(args.last) + "\n"
      case "show-ref":
        if args.last == "refs/heads/\(branchName)"
          || paletteBranch.map({ args.last == "refs/heads/\($0)" }) == true
        { output = oid + "\n" }
        else { result["exitCode"] = 1 }
      case "branch" where args.contains("--move"):
        XCTAssertEqual(payload["lease"] as? String, identity.serverID + "-lease")
        branchName = try XCTUnwrap(args.last)
        renamedBranches.append(branchName)
      case "stash" where args.contains("push"):
        XCTAssertEqual(payload["lease"] as? String, identity.serverID + "-lease")
        stashAttempts += 1
        result["exitCode"] = 1
      case "rev-parse":
        if args.contains("--show-toplevel") { output = root + "\n" }
        else if args.contains("--git-path"), let component = args.last {
          output = root + "/.git/" + component + "\n"
        } else if args.contains("--absolute-git-dir") || args.contains("--git-common-dir") {
          output = root + "/.git\n"
        } else {
          output = oid + "\n"
        }
      case "remote" where args.contains("get-url"):
        output = createRemoteURL.map { $0 + "\n" } ?? ""
      case "remote" where hasPublishedBranch: output = "origin\n"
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
