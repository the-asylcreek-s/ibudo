import IbudoCore
import IbudoServices
import XCTest

@MainActor
final class RuntimeLaunchBootstrapGitRemoteSyncNotificationTests: XCTestCase {
  func testSuccessNotifiesOnceAfterRefreshWithTheRefreshedSnapshot() async throws {
    let log = Log()
    let notifier = RecordingNotifier(log: log)
    let coordinator = makeCoordinator(
      notifier: notifier,
      refresh: { _, _ in
        log.events.append("refresh")
        return GitRemoteSyncRefreshAcceptance(
          accepted: true, localHeadChanged: false, snapshot: Self.snapshot(ahead: 2))
      })

    let admission = coordinator.start(Self.request(root: "/tmp/notify-success", action: .push))
    await coordinator.waitForIdle()
    try await waitForGitTest("notification") { !notifier.calls.isEmpty }

    XCTAssertEqual(log.events, ["refresh", "notify"])
    let call = try XCTUnwrap(notifier.calls.first)
    XCTAssertEqual(notifier.calls.count, 1)
    XCTAssertEqual(call.operationID, admission.operationID)
    XCTAssertEqual(call.repositoryID, GitRepositoryID(root: "/tmp/notify-success"))
    XCTAssertEqual(call.notice.title, "Pushed main")
    XCTAssertEqual(call.notice.body, "main is 2 ahead of origin/main")
    XCTAssertFalse(call.notice.isFailure)
  }

  func testFailureNotifies() async throws {
    let notifier = RecordingNotifier()
    let coordinator = makeCoordinator(
      notifier: notifier, outcome: .notApplied(.rejected),
      code: "git_remote_push_non_fast_forward")

    _ = coordinator.start(Self.request(root: "/tmp/notify-failure", action: .push))
    await coordinator.waitForIdle()
    try await waitForGitTest("notification") { !notifier.calls.isEmpty }

    let notice = try XCTUnwrap(notifier.calls.first?.notice)
    XCTAssertEqual(notice.title, "Push failed")
    XCTAssertEqual(notice.subtitle, "Remote operation was rejected.")
    XCTAssertTrue(notice.isFailure)
  }

  func testRejectedRefreshReportsTheReconciliationFailure() async throws {
    let notifier = RecordingNotifier()
    let coordinator = makeCoordinator(
      notifier: notifier,
      refresh: { _, _ in GitRemoteSyncRefreshAcceptance(accepted: false, localHeadChanged: false) })

    _ = coordinator.start(Self.request(root: "/tmp/notify-reconcile", action: .pull))
    await coordinator.waitForIdle()
    try await waitForGitTest("notification") { !notifier.calls.isEmpty }

    let notice = try XCTUnwrap(notifier.calls.first?.notice)
    // The pull itself landed; only the refresh afterwards needs attention.
    XCTAssertEqual(notice.title, "Pulled")
    XCTAssertEqual(notice.subtitle, "The operation needs your attention.")
    XCTAssertEqual(
      notice.body, "The remote operation finished, but ibùdó could not refresh the repository afterwards.")
  }

  func testAnUnconfirmedPushKeepsItsOwnMessageWhenTheRefreshFailsToo() async throws {
    let notifier = RecordingNotifier()
    let coordinator = makeCoordinator(
      notifier: notifier, outcome: .unresolved, code: "git_remote_push_unresolved",
      refresh: { _, _ in GitRemoteSyncRefreshAcceptance(accepted: false, localHeadChanged: false) })

    _ = coordinator.start(Self.request(root: "/tmp/notify-unconfirmed", action: .push))
    await coordinator.waitForIdle()
    try await waitForGitTest("notification") { !notifier.calls.isEmpty }

    let notice = try XCTUnwrap(notifier.calls.first?.notice)
    XCTAssertEqual(notice.title, "Push not confirmed")
    XCTAssertEqual(notice.subtitle, "The remote result could not be confirmed.")
    XCTAssertEqual(notice.body, "Fetch from the remote to see whether it went through.")
  }

  func testCancelledAndRejectedOperationsDoNotNotify() async throws {
    let notifier = RecordingNotifier()
    let outcomes = Outcomes([.cancelled, .succeeded])
    let coordinator = makeCoordinator(
      notifier: notifier, nextOutcome: { await outcomes.next() },
      currentGeneration: { $0.root == "/tmp/notify-stale" ? 2 : 1 })

    XCTAssertFalse(coordinator.start(Self.request(root: "/tmp/notify-stale")).accepted)
    XCTAssertTrue(coordinator.start(Self.request(root: "/tmp/notify-cancelled")).accepted)
    await coordinator.waitForIdle()
    XCTAssertTrue(coordinator.start(Self.request(root: "/tmp/notify-marker")).accepted)
    await coordinator.waitForIdle()
    try await waitForGitTest("marker notification") { !notifier.calls.isEmpty }

    XCTAssertEqual(
      notifier.calls.map(\.repositoryID), [GitRepositoryID(root: "/tmp/notify-marker")])
    XCTAssertTrue(notifier.running.isEmpty)
  }

  func testOperationFinishingWhileTerminatingDoesNotNotify() async throws {
    let notifier = RecordingNotifier()
    let gate = Gate()
    let coordinator = makeCoordinator(notifier: notifier, beforeResult: { await gate.suspend() })

    XCTAssertTrue(coordinator.start(Self.request(root: "/tmp/notify-terminating")).accepted)
    try await gate.waitUntilSuspended()
    XCTAssertEqual(notifier.running.count, 1)
    coordinator.beginTermination()
    await gate.resume()
    await coordinator.waitForIdle()
    for _ in 0..<20 { await Task.yield() }

    XCTAssertTrue(notifier.calls.isEmpty)
    XCTAssertTrue(notifier.running.isEmpty)
  }

  // MARK: - Helpers

  private func makeCoordinator(
    notifier: RecordingNotifier,
    outcome: GitRemoteSyncOutcome = .succeeded,
    code: String = "git_remote_succeeded",
    nextOutcome: (@Sendable () async -> GitRemoteSyncOutcome)? = nil,
    beforeResult: (@Sendable () async -> Void)? = nil,
    currentGeneration: @escaping GitRemoteSyncWorkflowCoordinator.CurrentGeneration = { _ in 1 },
    refresh: @escaping GitRemoteSyncWorkflowCoordinator.Refresh = { _, _ in
      GitRemoteSyncRefreshAcceptance(accepted: true, localHeadChanged: false, snapshot: RuntimeLaunchBootstrapGitRemoteSyncNotificationTests.snapshot())
    }
  ) -> GitRemoteSyncWorkflowCoordinator {
    GitRemoteSyncWorkflowCoordinator(
      execute: { action, _, _, _ in
        await beforeResult?()
        let resolved = await nextOutcome?() ?? outcome
        return GitRemoteSyncServiceResult(
          commandStartDisposition: .started, outcome: resolved,
          diagnosticCode: code, diagnosticMessage: "Done.",
          localRefreshEffect: GitRemoteSyncPolicy.localRefreshEffect(afterStarting: action))
      },
      currentGeneration: currentGeneration, refresh: refresh, notifier: notifier)
  }

  private static func snapshot(ahead: Int = 0) -> GitRepositorySnapshot {
    let objectID = try! GitObjectID(String(repeating: "a", count: 40))
    return GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: "/repo"), displayName: "repo",
      branch: GitBranchSnapshot(
        currentName: "main", upstreamName: "origin/main",
        upstreamRemoteName: try! GitRemoteName("origin"),
        upstreamRemoteFullRef: try! GitFullRef("refs/heads/main"),
        upstreamTrackingFullRef: try! GitFullRef("refs/remotes/origin/main"),
        upstreamTrackingObjectID: objectID, aheadCount: ahead),
      branches: [
        GitBranchEntry(
          fullRefName: "refs/heads/main", displayName: "main", kind: .local, objectID: objectID,
          upstreamFullRefName: "refs/remotes/origin/main", upstreamDisplayName: "origin/main",
          isCurrent: true)
      ])
  }

  private static func request(
    root: String, action: GitRemoteSyncAction = .fetch(try! GitRemoteName("origin"))
  ) -> GitRemoteSyncWorkflowRequest {
    GitRemoteSyncWorkflowRequest(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      authority: GitRemoteSyncAuthority(
        repositoryID: GitRepositoryID(root: root), contextGeneration: 1,
        localFullRef: try! GitFullRef("refs/heads/main"),
        localObjectID: try! GitObjectID(String(repeating: "a", count: 40)),
        configuredRemoteNames: [try! GitRemoteName("origin")],
        upstream: GitRemoteSyncUpstream(
          remoteName: try! GitRemoteName("origin"),
          remoteFullRef: try! GitFullRef("refs/heads/main"),
          remoteTrackingFullRef: try! GitFullRef("refs/remotes/origin/main"),
          remoteTrackingObjectID: try! GitObjectID(String(repeating: "b", count: 40))),
        preCommandRemoteObservation: nil),
      action: action)
  }
}

@MainActor
private final class Log {
  var events: [String] = []
}

@MainActor
private final class RecordingNotifier: GitRemoteSyncNotifying {
  struct Call {
    let notice: GitRemoteSyncNotice
    let repositoryID: GitRepositoryID
    let operationID: GitOperationID
  }

  private(set) var calls: [Call] = []
  private(set) var running: Set<GitOperationID> = []
  private let log: Log?

  init(log: Log? = nil) { self.log = log }

  func began(
    _ title: String, action: GitRemoteSyncAction, repositoryID: GitRepositoryID,
    operationID: GitOperationID, paneID: PaneContentID
  ) {
    running.insert(operationID)
  }

  func dropped(operationID: GitOperationID) { running.remove(operationID) }

  func notify(
    _ notice: GitRemoteSyncNotice, action: GitRemoteSyncAction, repositoryID: GitRepositoryID,
    operationID: GitOperationID
  ) async {
    running.remove(operationID)
    log?.events.append("notify")
    calls.append(Call(notice: notice, repositoryID: repositoryID, operationID: operationID))
  }
}

private actor Outcomes {
  private var remaining: [GitRemoteSyncOutcome]

  init(_ outcomes: [GitRemoteSyncOutcome]) { remaining = outcomes }

  func next() -> GitRemoteSyncOutcome { remaining.isEmpty ? .succeeded : remaining.removeFirst() }
}

private actor Gate {
  private var suspended = false
  private var continuation: CheckedContinuation<Void, Never>?

  func suspend() async {
    suspended = true
    await withCheckedContinuation { continuation = $0 }
  }

  func waitUntilSuspended(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForGitTest("gate to suspend", file: file, line: line) { suspended }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}
