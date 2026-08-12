import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRemoteSyncAuthoritySwiftPMTests")
struct GitRemoteSyncAuthoritySwiftPMTests {
  @Test
  func authorityRejectsSwitchBetweenFinalRefAndObjectReads() async {
    let service = GitRemoteSyncAuthorityService(
      commandRunner: FinalObservationSwitchingAuthorityRunner())

    await #expect(throws: GitContractError.self) {
      try await service.acquire(
        repoRoot: "/repo", contextGeneration: 1, requestID: GitRequestID("final-switch"))
    }
  }

  @Test(arguments: [false, true])
  func authorityRejectsMidAcquisitionBranchSwitch(headObjectChanges: Bool) async {
    let service = GitRemoteSyncAuthorityService(
      commandRunner: SwitchingAuthorityFixtureRunner(headObjectChanges: headObjectChanges))

    await #expect(throws: GitContractError.self) {
      try await service.acquire(
        repoRoot: "/repo", contextGeneration: 1, requestID: GitRequestID("switch"))
    }
  }

  @Test(arguments: [false, true])
  func authorityRejectsConfiguredRemoteChange(headObjectChanges: Bool) async {
    let service = GitRemoteSyncAuthorityService(
      commandRunner: ConfigSwitchingAuthorityFixtureRunner(headObjectChanges: headObjectChanges))

    await #expect(throws: GitContractError.self) {
      try await service.acquire(
        repoRoot: "/repo", contextGeneration: 1, requestID: GitRequestID("config-switch"))
    }
  }

  @Test
  func successiveAcquisitionsReadChangedBranchHeadUpstreamAndRemotes() async throws {
    let runner = MutableAuthorityFixtureRunner()
    let service = GitRemoteSyncAuthorityService(commandRunner: runner)
    let first = try await service.acquire(
      repoRoot: "/repo", contextGeneration: 1, requestID: GitRequestID("first"))
    await runner.changeAllFacts()

    let second = try await service.acquire(
      repoRoot: "/repo", contextGeneration: 2, requestID: GitRequestID("second"))
    let firstRef = try GitFullRef("refs/heads/main")
    let secondRef = try GitFullRef("refs/heads/topic")
    let firstOID = try GitObjectID(MutableAuthorityFixtureRunner.firstOID)
    let secondOID = try GitObjectID(MutableAuthorityFixtureRunner.secondOID)
    let firstRemote = try GitRemoteName("team/origin")
    let secondRemote = try GitRemoteName("fork")
    let firstRemoteRef = try GitFullRef("refs/heads/release/custom")
    let secondRemoteRef = try GitFullRef("refs/heads/topic/custom")

    #expect(first.localFullRef == firstRef)
    #expect(second.localFullRef == secondRef)
    #expect(first.localObjectID == firstOID)
    #expect(second.localObjectID == secondOID)
    #expect(first.upstream?.remoteName == firstRemote)
    #expect(second.upstream?.remoteName == secondRemote)
    #expect(first.upstream?.remoteFullRef == firstRemoteRef)
    #expect(second.upstream?.remoteFullRef == secondRemoteRef)
    #expect(first.configuredRemoteNames.map(\.rawValue) == ["team/origin"])
    #expect(second.configuredRemoteNames.map(\.rawValue) == ["fork"])
  }

  @Test
  func attachedAuthorityRetainsExactCustomUpstreamAndOptionLikeRemotes() async throws {
    let runner = AuthorityFixtureRunner(attached: true, trackingRefExists: true)
    let service = GitRemoteSyncAuthorityService(commandRunner: runner)

    let authority = try await service.acquire(
      repoRoot: "/repo", contextGeneration: 7, requestID: GitRequestID("authority"))
    let localRef = try GitFullRef("refs/heads/topic")
    let headOID = try GitObjectID(AuthorityFixtureRunner.headOID)
    let remoteName = try GitRemoteName("team/origin")
    let remoteRef = try GitFullRef("refs/heads/release/custom")
    let trackingRef = try GitFullRef("refs/cache/truth/topic")
    let trackingOID = try GitObjectID(AuthorityFixtureRunner.trackOID)

    #expect(authority.contextGeneration == 7)
    #expect(authority.localFullRef == localRef)
    #expect(authority.localObjectID == headOID)
    #expect(
      authority.configuredRemoteNames.map(\.rawValue) == ["--all", "-evil", "team", "team/origin"])
    #expect(authority.upstream?.remoteName == remoteName)
    #expect(authority.upstream?.remoteFullRef == remoteRef)
    #expect(authority.upstream?.remoteTrackingFullRef == trackingRef)
    #expect(authority.upstream?.remoteTrackingObjectID == trackingOID)
  }

  @Test
  func detachedAuthorityHasNoExecutableLocalRefOrUpstream() async throws {
    let authority = try await GitRemoteSyncAuthorityService(
      commandRunner: AuthorityFixtureRunner(attached: false, trackingRefExists: false)
    ).acquire(repoRoot: "/repo", contextGeneration: 1, requestID: GitRequestID("detached"))
    let headOID = try GitObjectID(AuthorityFixtureRunner.headOID)

    #expect(authority.localFullRef == nil)
    #expect(authority.upstream == nil)
    #expect(authority.localObjectID == headOID)
  }

  @Test
  func missingExactTrackingRefKeepsUpstreamButDropsTrackingAuthority() async throws {
    let authority = try await GitRemoteSyncAuthorityService(
      commandRunner: AuthorityFixtureRunner(attached: true, trackingRefExists: false)
    ).acquire(repoRoot: "/repo", contextGeneration: 1, requestID: GitRequestID("missing"))
    let remoteName = try GitRemoteName("team/origin")
    let trackingRef = try GitFullRef("refs/cache/truth/topic")

    #expect(authority.upstream?.remoteName == remoteName)
    #expect(authority.upstream?.remoteTrackingFullRef == trackingRef)
    #expect(authority.upstream?.remoteTrackingObjectID == nil)
    #expect(authority.upstream?.hasTrackingAuthority == false)
  }

  @Test
  func attachedAuthorityCanHaveNoConfiguredUpstream() async throws {
    let authority = try await GitRemoteSyncAuthorityService(
      commandRunner: AuthorityFixtureRunner(
        attached: true, trackingRefExists: false, hasUpstream: false)
    ).acquire(repoRoot: "/repo", contextGeneration: 1, requestID: GitRequestID("none"))
    let localRef = try GitFullRef("refs/heads/topic")

    #expect(authority.localFullRef == localRef)
    #expect(authority.upstream == nil)
  }

  @Test
  func attachedUnbornAuthorityRetainsSymbolicRefWithoutObject() async throws {
    let authority = try await GitRemoteSyncAuthorityService(
      commandRunner: AuthorityFixtureRunner(
        attached: true, trackingRefExists: false, hasUpstream: false,
        hasHeadObject: false)
    ).acquire(repoRoot: "/repo", contextGeneration: 1, requestID: GitRequestID("unborn"))

    #expect(authority.localFullRef == (try GitFullRef("refs/heads/topic")))
    #expect(authority.localObjectID == nil)
    #expect(authority.upstream == nil)
  }

  @Test
  func attachedAuthorityRejectsSymbolicHeadOutsideLocalBranches() async {
    let service = GitRemoteSyncAuthorityService(
      commandRunner: AuthorityFixtureRunner(
        attached: true,
        trackingRefExists: false,
        attachedRef: "refs/tags/topic"))

    await #expect(throws: GitContractError.self) {
      try await service.acquire(
        repoRoot: "/repo", contextGeneration: 1, requestID: GitRequestID("wrong-kind"))
    }
  }

  @Test
  func pullContinuationUsesGitResolvedMarkersAndConflictStatus() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let gitDirectory = directory.appendingPathComponent(".git")
    try FileManager.default.createDirectory(at: gitDirectory, withIntermediateDirectories: true)
    try Data().write(to: gitDirectory.appendingPathComponent("MERGE_HEAD"))
    try FileManager.default.createDirectory(
      at: gitDirectory.appendingPathComponent("rebase-merge"), withIntermediateDirectories: true)
    let service = GitRemoteSyncAuthorityService(
      commandRunner: ContinuationFixtureRunner(root: directory.path))

    let observation = try await service.observePullContinuation(
      repoRoot: directory.path, requestID: GitRequestID("continuation"))

    #expect(observation.mergeInProgress)
    #expect(observation.rebaseInProgress)
    #expect(observation.hasConflicts)
    #expect(observation.needsUserAction)
  }

  @Test(arguments: [Data([0xFF]), task2ExcessPullStatusRecords()])
  func pullContinuationRejectsMalformedOrExcessStatus(status: Data) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = GitRemoteSyncAuthorityService(
      commandRunner: ContinuationFixtureRunner(root: directory.path, status: status))

    await #expect(throws: GitContractError.self) {
      try await service.observePullContinuation(
        repoRoot: directory.path, requestID: GitRequestID("malformed-status"))
    }
  }

  @Test
  func pullContinuationRejectsTruncatedStatus() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = GitRemoteSyncAuthorityService(
      commandRunner: ContinuationFixtureRunner(
        root: directory.path, status: Data(), statusTruncated: true))

    await #expect(throws: GitContractError.self) {
      try await service.observePullContinuation(
        repoRoot: directory.path, requestID: GitRequestID("truncated-status"))
    }
  }
}

private actor FinalObservationSwitchingAuthorityRunner: GitCommandRunning {
  private static let oid = "1111111111111111111111111111111111111111"
  private var symbolicReads = 0

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    switch request.arguments.first {
    case "rev-parse" where request.arguments.contains("--show-toplevel"):
      return .succeeded(stdout: Data("/repo\n".utf8), stderr: Data())
    case "symbolic-ref":
      symbolicReads += 1
      let ref = symbolicReads > 2 ? "refs/heads/topic" : "refs/heads/main"
      return .succeeded(stdout: Data("\(ref)\n".utf8), stderr: Data())
    case "rev-parse":
      return .succeeded(stdout: Data("\(Self.oid)\n".utf8), stderr: Data())
    case "remote":
      return .succeeded(stdout: Data("origin\n".utf8), stderr: Data())
    case "for-each-ref":
      let fields = [
        "refs/heads/main", Self.oid, "refs/remotes/origin/main", "origin", "refs/heads/main",
      ]
      return .succeeded(
        stdout: Data((fields.joined(separator: "\0") + "\0\n").utf8), stderr: Data())
    case "show-ref":
      return .succeeded(stdout: Data("\(Self.oid)\n".utf8), stderr: Data())
    default:
      return .failed(exitCode: 2, stdout: Data(), stderr: Data())
    }
  }
}

private actor SwitchingAuthorityFixtureRunner: GitCommandRunning {
  private static let firstOID = "1111111111111111111111111111111111111111"
  private static let secondOID = "2222222222222222222222222222222222222222"

  let headObjectChanges: Bool
  private var symbolicReads = 0
  private var headReads = 0

  init(headObjectChanges: Bool) {
    self.headObjectChanges = headObjectChanges
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    switch request.arguments.first {
    case "rev-parse" where request.arguments.contains("--show-toplevel"):
      return .succeeded(stdout: Data("/repo\n".utf8), stderr: Data())
    case "symbolic-ref":
      symbolicReads += 1
      let ref = symbolicReads == 1 ? "refs/heads/main" : "refs/heads/topic"
      return .succeeded(stdout: Data("\(ref)\n".utf8), stderr: Data())
    case "rev-parse":
      headReads += 1
      let oid = headReads > 1 && headObjectChanges ? Self.secondOID : Self.firstOID
      return .succeeded(stdout: Data("\(oid)\n".utf8), stderr: Data())
    case "remote":
      return .succeeded(stdout: Data("origin\n".utf8), stderr: Data())
    case "for-each-ref":
      let fields = [
        "refs/heads/main", Self.firstOID, "refs/remotes/origin/main", "origin",
        "refs/heads/main",
      ]
      return .succeeded(
        stdout: Data((fields.joined(separator: "\0") + "\0\n").utf8), stderr: Data())
    case "show-ref":
      return .succeeded(stdout: Data("\(Self.firstOID)\n".utf8), stderr: Data())
    default:
      return .failed(exitCode: 2, stdout: Data(), stderr: Data())
    }
  }
}

private actor ConfigSwitchingAuthorityFixtureRunner: GitCommandRunning {
  private static let firstOID = "1111111111111111111111111111111111111111"
  private static let secondOID = "2222222222222222222222222222222222222222"
  private let headObjectChanges: Bool
  private var remoteReads = 0
  private var headReads = 0

  init(headObjectChanges: Bool) {
    self.headObjectChanges = headObjectChanges
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    switch request.arguments.first {
    case "rev-parse" where request.arguments.contains("--show-toplevel"):
      return .succeeded(stdout: Data("/repo\n".utf8), stderr: Data())
    case "symbolic-ref":
      return .succeeded(stdout: Data("refs/heads/main\n".utf8), stderr: Data())
    case "rev-parse" where request.arguments.contains("refs/remotes/origin/main"):
      return .succeeded(stdout: Data("\(Self.firstOID)\n".utf8), stderr: Data())
    case "rev-parse":
      headReads += 1
      let oid = headObjectChanges && headReads > 1 ? Self.secondOID : Self.firstOID
      return .succeeded(stdout: Data("\(oid)\n".utf8), stderr: Data())
    case "remote":
      remoteReads += 1
      let remote = remoteReads == 1 ? "origin" : "backup"
      return .succeeded(stdout: Data("\(remote)\n".utf8), stderr: Data())
    case "for-each-ref":
      let fields = [
        "refs/heads/main", Self.firstOID, "refs/remotes/origin/main", "origin",
        "refs/heads/main",
      ]
      return .succeeded(
        stdout: Data((fields.joined(separator: "\0") + "\0\n").utf8), stderr: Data())
    case "show-ref":
      return .succeeded(stdout: Data("\(Self.firstOID)\n".utf8), stderr: Data())
    default:
      return .failed(exitCode: 2, stdout: Data(), stderr: Data())
    }
  }
}

private actor MutableAuthorityFixtureRunner: GitCommandRunning {
  static let firstOID = "1111111111111111111111111111111111111111"
  static let secondOID = "2222222222222222222222222222222222222222"

  private var changed = false

  func changeAllFacts() {
    changed = true
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    let localRef = changed ? "refs/heads/topic" : "refs/heads/main"
    let objectID = changed ? Self.secondOID : Self.firstOID
    let remote = changed ? "fork" : "team/origin"
    let remoteRef = changed ? "refs/heads/topic/custom" : "refs/heads/release/custom"
    switch request.arguments.first {
    case "rev-parse" where request.arguments.contains("--show-toplevel"):
      return .succeeded(stdout: Data("/repo\n".utf8), stderr: Data())
    case "symbolic-ref":
      return .succeeded(stdout: Data("\(localRef)\n".utf8), stderr: Data())
    case "rev-parse":
      return .succeeded(stdout: Data("\(objectID)\n".utf8), stderr: Data())
    case "remote":
      return .succeeded(stdout: Data("\(remote)\n".utf8), stderr: Data())
    case "for-each-ref":
      let fields = [
        localRef, objectID, "refs/cache/truth/topic", remote, remoteRef,
      ]
      return .succeeded(
        stdout: Data((fields.joined(separator: "\0") + "\0\n").utf8), stderr: Data())
    case "show-ref":
      return .succeeded(stdout: Data("\(objectID)\n".utf8), stderr: Data())
    default:
      return .failed(exitCode: 2, stdout: Data(), stderr: Data())
    }
  }
}

private func task2ExcessPullStatusRecords() -> Data {
  Data(Array(repeating: "1 .M N... file\0", count: 1_001).joined().utf8)
}

private actor AuthorityFixtureRunner: GitCommandRunning {
  static let headOID = "1111111111111111111111111111111111111111"
  static let trackOID = "2222222222222222222222222222222222222222"

  let attached: Bool
  let trackingRefExists: Bool
  let hasUpstream: Bool
  let attachedRef: String
  let hasHeadObject: Bool

  init(
    attached: Bool,
    trackingRefExists: Bool,
    hasUpstream: Bool = true,
    attachedRef: String = "refs/heads/topic",
    hasHeadObject: Bool = true
  ) {
    self.attached = attached
    self.trackingRefExists = trackingRefExists
    self.hasUpstream = hasUpstream
    self.attachedRef = attachedRef
    self.hasHeadObject = hasHeadObject
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    switch request.arguments.first {
    case "rev-parse" where request.arguments.contains("--show-toplevel"):
      return .succeeded(stdout: Data("/repo\n".utf8), stderr: Data())
    case "symbolic-ref":
      return attached
        ? .succeeded(stdout: Data("\(attachedRef)\n".utf8), stderr: Data())
        : .failed(exitCode: 1, stdout: Data(), stderr: Data())
    case "rev-parse" where request.arguments.contains("refs/cache/truth/topic"):
      return trackingRefExists
        ? .succeeded(stdout: Data("\(Self.trackOID)\n".utf8), stderr: Data())
        : .failed(exitCode: 1, stdout: Data(), stderr: Data())
    case "rev-parse":
      return hasHeadObject
        ? .succeeded(stdout: Data("\(Self.headOID)\n".utf8), stderr: Data())
        : .failed(exitCode: 1, stdout: Data(), stderr: Data())
    case "remote":
      return .succeeded(
        stdout: Data("team/origin\nteam\n-evil\n--all\nteam/origin\n".utf8), stderr: Data())
    case "for-each-ref":
      let fields = [
        attachedRef, Self.headOID,
        hasUpstream ? "refs/cache/truth/topic" : "",
        hasUpstream ? "team/origin" : "",
        hasUpstream ? "refs/heads/release/custom" : "",
      ]
      return .succeeded(
        stdout: Data((fields.joined(separator: "\0") + "\0\n").utf8), stderr: Data())
    case "show-ref":
      return .failed(exitCode: 1, stdout: Data(), stderr: Data())
    default:
      return .failed(exitCode: 2, stdout: Data(), stderr: Data("unexpected".utf8))
    }
  }
}

private actor ContinuationFixtureRunner: GitCommandRunning {
  let root: String
  let status: Data
  let statusTruncated: Bool

  init(
    root: String,
    status: Data = Data(
      "u UU N... 100644 100644 100644 100644 1111111111111111111111111111111111111111 2222222222222222222222222222222222222222 3333333333333333333333333333333333333333 conflict.txt\0"
        .utf8),
    statusTruncated: Bool = false
  ) {
    self.root = root
    self.status = status
    self.statusTruncated = statusTruncated
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    if request.arguments == ["rev-parse", "--show-toplevel"] {
      return .succeeded(stdout: Data("\(root)\n".utf8), stderr: Data())
    }
    if request.arguments.starts(with: ["rev-parse", "--git-path"]),
      let marker = request.arguments.last
    {
      return .succeeded(stdout: Data(".git/\(marker)\n".utf8), stderr: Data())
    }
    if request.arguments.first == "status" {
      return GitCommandResult(
        stdout: status, stderr: Data(), exitCode: 0, commandSummary: "git status",
        stdoutTruncated: statusTruncated)
    }
    return .failed(exitCode: 2, stdout: Data(), stderr: Data())
  }
}
