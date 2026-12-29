import Foundation
import IbudoCore
import Testing

@Suite("GitRemoteSyncNoticeSwiftPMTests")
struct GitRemoteSyncNoticeSwiftPMTests {
  private static let origin = try! GitRemoteName("origin")
  private static let originMain = try! GitFullRef("refs/remotes/origin/main")
  private static let objectID = try! GitObjectID(String(repeating: "a", count: 40))

  private static func snapshot(
    branch: String? = "main", upstream: Bool = true, trackingExists: Bool = true,
    ahead: Int = 0, behind: Int = 0, detached: Bool = false
  ) -> GitRepositorySnapshot {
    let entry = GitBranchEntry(
      fullRefName: "refs/heads/\(branch ?? "main")", displayName: branch ?? "main",
      kind: .local, objectID: objectID,
      upstreamFullRefName: upstream ? "refs/remotes/origin/main" : nil,
      upstreamDisplayName: upstream ? "origin/main" : nil, isCurrent: !detached)
    return GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: "/repo"), displayName: "repo",
      branch: GitBranchSnapshot(
        currentName: detached ? nil : branch,
        upstreamName: upstream ? "origin/main" : nil,
        upstreamRemoteName: upstream ? origin : nil,
        upstreamRemoteFullRef: upstream ? try! GitFullRef("refs/heads/main") : nil,
        upstreamTrackingFullRef: upstream ? originMain : nil,
        upstreamTrackingObjectID: upstream && trackingExists ? objectID : nil,
        aheadCount: ahead, behindCount: behind, isDetached: detached,
        detachedHeadOID: detached ? objectID.rawValue : nil),
      branches: [entry])
  }

  private static func success(
    _ action: GitRemoteSyncAction, _ snapshot: GitRepositorySnapshot?
  ) -> GitRemoteSyncNotice? {
    GitRemoteSyncNotice.make(
      action: action, outcome: .succeeded, diagnosticCode: nil, snapshot: snapshot)
  }

  @Test(arguments: [
    (snapshot(), "main is up to date with origin/main"),
    (snapshot(ahead: 2), "main is 2 ahead of origin/main"),
    (snapshot(behind: 3), "main is 3 behind origin/main"),
    (snapshot(ahead: 2, behind: 3), "main is 2 ahead, 3 behind origin/main"),
    (snapshot(upstream: false), "main has no upstream"),
    (snapshot(trackingExists: false), "main's upstream origin/main no longer exists"),
  ])
  func successBodyStatesTheBranchRelation(snapshot: GitRepositorySnapshot, body: String) {
    let notice = Self.success(.push, snapshot)

    #expect(notice?.body == body)
    #expect(notice?.subtitle == "repo")
    #expect(notice?.isFailure == false)
  }

  @Test
  func droppedConnectionSaysTheOperationNeverStarted() {
    let notice = GitRemoteSyncNotice.make(
      action: .push, outcome: .notApplied(.rejected), diagnosticCode: "git_connection_dropped",
      snapshot: nil)
    #expect(notice?.title == "Push failed")
    #expect(notice?.detail == "The connection dropped before this could start. Nothing was sent.")
  }

  @Test
  func unreadableRepositoryIsNotBlamedOnTheRemote() {
    let notice = GitRemoteSyncNotice.make(
      action: .push, outcome: .notApplied(.rejected),
      diagnosticCode: "git_remote_sync_repository_unreadable", snapshot: nil)
    #expect(notice?.title == "Push failed")
    #expect(notice?.subtitle == "The repository could not be read.")
    #expect(notice?.body == "It may have changed while Git was reading it. Nothing was sent.")
  }

  @Test(arguments: [
    (GitRemoteSyncAction.fetchPrune(origin), "Fetched origin (pruned)", "Fetch failed"),
    (.fetchAll, "Fetched all remotes", "Fetch failed"),
    (.pullMerge, "Pulled from origin", "Pull failed"),
    (.pullRebase, "Pulled from origin", "Pull failed"),
    (
      .deleteRemoteBranch(origin, try! GitFullRef("refs/heads/topic/x"), objectID),
      "Deleted origin/topic/x", "Delete origin/topic/x failed"
    ),
  ])
  func networkVariantsAreNamedByWhatTheyDid(
    action: GitRemoteSyncAction, success: String, failure: String
  ) {
    #expect(Self.success(action, Self.snapshot())?.title == success)
    let failed = GitRemoteSyncNotice.make(
      action: action, outcome: .notApplied(.rejected), diagnosticCode: nil, snapshot: nil)
    #expect(failed?.title == failure)
    #expect(failed?.isFailure == true)
  }

  @Test(arguments: [
    (GitRemoteSyncOutcome.notApplied(.rejected), "Failed: fork. Authentication failed"),
    (.authenticationRequired, "Some remotes could not be fetched. Failed: fork. Authentication failed. Check the configured Git credential helper or askpass integration."),
  ])
  func partialFetchAllSaysSomeRemotesFailed(outcome: GitRemoteSyncOutcome, body: String) {
    let notice = GitRemoteSyncNotice.make(
      action: .fetchAll, outcome: outcome, diagnosticCode: "git_remote_fetch_all_partial",
      diagnosticMessage: "Failed: fork. Authentication failed", snapshot: nil)

    #expect(notice?.body == body)
    #expect(
      notice?.subtitle
        == (outcome == .authenticationRequired
          ? "Authentication is required." : "Not every remote could be fetched."))
  }

  @Test
  func deletingARemoteBranchSaysNothingAboutTheCurrentBranch() {
    let action = GitRemoteSyncAction.deleteRemoteBranch(
      Self.origin, try! GitFullRef("refs/heads/topic"), Self.objectID)

    #expect(Self.success(action, Self.snapshot())?.body == "")
  }

  @Test
  func detachedHeadOrMissingSnapshotHasNoRelation() {
    #expect(Self.success(.fetch(Self.origin), Self.snapshot(detached: true))?.body == "")
    #expect(Self.success(.fetch(Self.origin), nil)?.body == "")
  }

  @Test
  func successTitlesNameTheActionTarget() {
    let snapshot = Self.snapshot()

    #expect(Self.success(.fetch(Self.origin), snapshot)?.title == "Fetched origin")
    #expect(Self.success(.pull, snapshot)?.title == "Pulled from origin")
    #expect(Self.success(.push, snapshot)?.title == "Pushed main")
    #expect(Self.success(.publish(Self.origin), snapshot)?.title == "Published main to origin")
  }

  @Test
  func failureTitlesNameTheAction() {
    let titles = [
      (GitRemoteSyncAction.fetch(Self.origin), "Fetch failed"),
      (.pull, "Pull failed"),
      (.push, "Push failed"),
      (.publish(Self.origin), "Publish failed"),
    ]
    for (action, title) in titles {
      let notice = GitRemoteSyncNotice.make(
        action: action, outcome: .notApplied(.rejected), diagnosticCode: nil, snapshot: nil)
      #expect(notice?.title == title)
      #expect(notice?.isFailure == true)
    }
  }

  @Test
  func anUnconfirmedOperationIsNotCalledAFailure() {
    let notice = GitRemoteSyncNotice.make(
      action: .push, outcome: .unresolved, diagnosticCode: nil, snapshot: nil)
    #expect(notice?.title == "Push not confirmed")
  }

  @Test(arguments: [
    (
      GitRemoteSyncOutcome.authenticationRequired, nil,
      "Authentication is required. Check the configured Git credential helper or askpass integration."
    ),
    (.timedOut, nil, "Remote operation timed out."),
    (.notApplied(.rejected), "main is protected.", "main is protected."),
  ])
  func oneTextSaysWhyWithoutRepeatingTheTitle(
    outcome: GitRemoteSyncOutcome, reason: String?, detail: String
  ) {
    let notice = GitRemoteSyncNotice.make(
      action: .push, outcome: outcome,
      diagnosticCode: reason == nil ? nil : "git_remote_push_rejected", diagnosticMessage: reason,
      snapshot: nil)
    #expect(notice?.detail == detail)
  }

  @Test
  func failureSubtitleIsTheOutcomeTitle() {
    let outcomes: [(GitRemoteSyncOutcome, String)] = [
      (.notApplied(.rejected), "Remote operation was rejected."),
      (.authenticationRequired, "Authentication is required."),
      (.needsUserAction, "The operation needs your attention."),
      (.timedOut, "Remote operation timed out."),
      (.unresolved, "The remote result could not be confirmed."),
    ]
    for (outcome, subtitle) in outcomes {
      let notice = GitRemoteSyncNotice.make(
        action: .push, outcome: outcome, diagnosticCode: nil, snapshot: nil)
      #expect(notice?.subtitle == subtitle)
    }
  }

  @Test
  func cancelledAndStaleOperationsAreNotAnnounced() {
    for outcome in [GitRemoteSyncOutcome.cancelled, .stale] {
      #expect(
        GitRemoteSyncNotice.make(
          action: .pull, outcome: outcome, diagnosticCode: nil, snapshot: Self.snapshot()) == nil)
    }
  }

  @Test
  func timedOutOperationNotifiesWithoutDetail() {
    let notice = GitRemoteSyncNotice.make(
      action: .pull, outcome: .timedOut, diagnosticCode: nil, snapshot: Self.snapshot())

    #expect(notice?.title == "Pull failed")
    #expect(notice?.body == "")
  }

  @Test
  func reconciliationFailureUsesTheFailureCopy() {
    let notice = GitRemoteSyncNotice.make(
      action: .push, outcome: .needsUserAction,
      diagnosticCode: "git_remote_refresh_reconciliation_failed", snapshot: nil)

    #expect(notice?.title == "Push failed")
    #expect(notice?.body == "The remote operation finished, but ibùdó could not refresh the repository afterwards.")
    #expect(notice?.isFailure == true)
  }

  @Test(arguments: [
    "git_remote_push_rejected", "git_remote_push_not_applied", "git_remote_publish_not_applied",
    "git_remote_delete_rejected", "git_remote_sync_failed",
  ])
  func refusalShowsTheReasonGitGave(code: String) {
    let notice = GitRemoteSyncNotice.make(
      action: .push, outcome: .notApplied(.rejected), diagnosticCode: code,
      diagnosticMessage: "Changes must be made through a pull request.", snapshot: nil)

    #expect(notice?.body == "Changes must be made through a pull request.")
  }

  @Test(arguments: [
    (GitRemoteSyncOutcome.notApplied(.rejected), "git_remote_unreachable",
      "Nothing was sent. Check your connection and the remote's address."),
    (.needsUserAction, "git_remote_pull_needs_user_action",
      "Complete or abort the current merge or rebase in Git."),
    (.needsUserAction, "other",
      "Inspect the Git operation state before taking another action."),
    (.notApplied(.rejected), "git_remote_push_destination_absent",
      "The upstream branch no longer exists on the remote. Nothing was pushed."),
    (.notApplied(.rejected), "git_remote_push_non_fast_forward",
      "Fetch the remote changes and integrate them into the local branch before pushing again."),
    (.authenticationRequired, "git_remote_authentication_required",
      "Check the configured Git credential helper or askpass integration."),
    (.unresolved, "git_remote_push_unresolved",
      "Fetch from the remote to see whether it went through."),
    (.needsUserAction, "git_remote_refresh_reconciliation_failed",
      "The remote operation finished, but ibùdó could not refresh the repository afterwards."),
  ])
  func failureBodyIsTheOperationSpecificDetail(
    outcome: GitRemoteSyncOutcome, code: String, detail: String
  ) {
    let notice = GitRemoteSyncNotice.make(
      action: .push, outcome: outcome, diagnosticCode: code, snapshot: nil)

    #expect(notice?.body == detail)
    for forbidden in ["retry", "force", "publish"] {
      #expect(!detail.localizedCaseInsensitiveContains(forbidden), "\(code)")
    }
  }
}
