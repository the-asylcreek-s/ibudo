import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitPanelRemoteSyncTests: XCTestCase {
  func testAttachedUpstreamProjectsExplicitFetchPullAndPush() throws {
    let model = GitPanelRemoteSyncModel(
      context: context(
        branches: try attachedBranches(remote: "team"),
        remotes: [try GitRemoteName("team")],
        ahead: 2,
        behind: 3
      ),
      projection: nil
    )

    XCTAssertEqual(model.fetch.request, ActionRequest(id: "git.fetch"))
    XCTAssertEqual(model.pull.request, ActionRequest(id: "git.pull"))
    XCTAssertEqual(model.pushOrPublish.request, ActionRequest(id: "git.push"))
    XCTAssertEqual(model.pull.title, "Pull 3")
    XCTAssertEqual(model.pushOrPublish.title, "Push 2")
    XCTAssertEqual(model.cachedCountsHelp, "Locally known: 3 behind, 2 ahead")
  }

  func testNoUpstreamUsesPublishAndNamesSoleRemote() throws {
    let remote = try GitRemoteName("release")
    let model = GitPanelRemoteSyncModel(
      context: context(branches: try localBranches(), remotes: [remote]),
      projection: nil)

    XCTAssertEqual(model.fetch.request, ActionRequest(id: "git.fetch"))
    XCTAssertEqual(model.pull.unavailableReason, "No exact upstream is configured for this branch.")
    XCTAssertEqual(model.pushOrPublish.title, "Publish")
    XCTAssertEqual(model.pushOrPublish.request, ActionRequest(id: "git.publish"))
    XCTAssertEqual(model.pushOrPublish.help, "Publish using exact remote release.")
  }

  func testManyRemotesRequireExactFetchAndPublishSelectionWithoutOriginPreference() throws {
    let remotes = try ["origin", "--all", "-evil"].map(GitRemoteName.init)
    let model = GitPanelRemoteSyncModel(
      context: context(branches: try localBranches(), remotes: remotes),
      projection: nil)

    XCTAssertNil(model.fetch.request)
    XCTAssertEqual(model.fetch.pickerAction, .fetch)
    XCTAssertEqual(model.fetch.pickerOptions.map(\.title), ["origin", "--all", "-evil"])
    XCTAssertEqual(model.pushOrPublish.pickerAction, .publish)
    XCTAssertEqual(
      model.request(for: model.fetch, choosing: remotes[1]),
      ActionRequest(id: "git.fetch", payload: ["remote": .string("--all")]))
    XCTAssertEqual(
      model.request(for: model.pushOrPublish, choosing: remotes[2]),
      ActionRequest(id: "git.publish", payload: ["remote": .string("-evil")]))
  }

  func testDetachedBranchKeepsSoleRemoteFetchAndDisablesOtherActions() throws {
    let remote = try GitRemoteName("team")
    let model = GitPanelRemoteSyncModel(
      context: context(
        branches: [], remotes: [remote], currentName: nil, isDetached: true),
      projection: nil)

    XCTAssertEqual(model.fetch.request, ActionRequest(id: "git.fetch"))
    XCTAssertEqual(model.pull.unavailableReason, "This action requires an attached branch.")
    XCTAssertEqual(
      model.pushOrPublish.unavailableReason,
      "This action requires an attached branch.")
  }

  func testNoRemoteShowsSetupGuidanceWithoutExecutableRequests() throws {
    let model = GitPanelRemoteSyncModel(
      context: context(branches: try localBranches(), remotes: []),
      projection: nil)

    XCTAssertNil(model.fetch.request)
    XCTAssertEqual(model.fetch.unavailableReason, "Configure a Git remote first.")
    XCTAssertEqual(model.pushOrPublish.title, "Publish")
    XCTAssertNil(model.pushOrPublish.request)
    XCTAssertEqual(
      model.pushOrPublish.unavailableReason,
      "Configure a Git remote first.")
  }

  func testMissingTrackingRefDisablesPullAndPush() throws {
    let remote = try GitRemoteName("team")
    let model = GitPanelRemoteSyncModel(
      context: context(
        branches: try localBranches(upstreamRemote: "team"), remotes: [remote],
        upstreamRemoteName: remote),
      projection: nil)

    XCTAssertEqual(model.fetch.request, ActionRequest(id: "git.fetch"))
    XCTAssertNil(model.pull.request)
    XCTAssertNil(model.pushOrPublish.request)
    XCTAssertEqual(model.pushOrPublish.title, "Push")
    XCTAssertEqual(
      model.pull.unavailableReason,
      "Fetch the exact upstream before pulling or pushing.")
  }

  func testOptionLikeUpstreamKeepsPushAndGivesStablePullGuidance() throws {
    let remote = try GitRemoteName("-evil")
    let model = GitPanelRemoteSyncModel(
      context: context(
        branches: try attachedBranches(remote: "-evil"), remotes: [remote]),
      projection: nil)

    XCTAssertEqual(model.fetch.request, ActionRequest(id: "git.fetch"))
    XCTAssertEqual(model.pushOrPublish.request, ActionRequest(id: "git.push"))
    XCTAssertEqual(
      model.pull.unavailableReason,
      "Rename or reconfigure the upstream remote before pulling.")
  }

  func testPendingOperationDisablesEveryControlAndKeepsCachedCounts() throws {
    let remote = try GitRemoteName("team")
    let repositoryID = GitRepositoryID(root: "/repo")
    let projection = GitPanelRemoteSyncProjection(
      contextGeneration: 1,
      projection: GitRemoteSyncProjection(
        repositoryID: repositoryID,
        pending: GitRemoteSyncPendingOperation(
          operationID: GitOperationID("operation"), action: .publish(remote))))
    let model = GitPanelRemoteSyncModel(
      context: context(
        branches: try localBranches(), remotes: [remote], ahead: 4, behind: 1),
      projection: projection)

    XCTAssertEqual(model.pendingTitle, "Publishing…")
    XCTAssertEqual(model.pendingActionID, "git.publish")
    XCTAssertTrue(model.controls.allSatisfy { !$0.isEnabled })
    XCTAssertEqual(model.cachedCountsHelp, "Locally known: 1 behind, 4 ahead")
  }

  func testEveryPendingActionHasAnActiveLabel() throws {
    let remote = try GitRemoteName("team")
    let repositoryID = GitRepositoryID(root: "/repo")
    let expectations: [(GitRemoteSyncAction, String, ActionID)] = [
      (.fetch(remote), "Fetching…", "git.fetch"),
      (.pull, "Pulling…", "git.pull"),
      (.push, "Pushing…", "git.push"),
      (.publish(remote), "Publishing…", "git.publish"),
    ]
    for (action, title, actionID) in expectations {
      let projection = GitPanelRemoteSyncProjection(
        contextGeneration: 1,
        projection: GitRemoteSyncProjection(
          repositoryID: repositoryID,
          pending: GitRemoteSyncPendingOperation(
            operationID: GitOperationID(title), action: action)))
      let model = GitPanelRemoteSyncModel(
        context: context(
          branches: try attachedBranches(remote: "team"), remotes: [remote]),
        projection: projection)
      XCTAssertEqual(model.pendingTitle, title)
      XCTAssertEqual(model.pendingActionID, actionID)
    }
  }

  func testStaleAuthorityDisablesEveryControl() throws {
    let context = context(
      branches: try localBranches(), remotes: [try GitRemoteName("team")])
    let stale = GitRemoteSyncPolicy.availability(
      for: .localRepository(
        GitRemoteSyncCachedAuthority(
          repositoryID: context.repositoryID, contextGeneration: 1,
          localFullRef: try GitFullRef("refs/heads/main"),
          localObjectID: try GitObjectID(String(repeating: "a", count: 40)),
          configuredRemoteNames: [try GitRemoteName("team")], upstream: nil,
          aheadCount: 0, behindCount: 0),
        isBusy: false, isAuthorityStale: true, unresolvedBlock: nil))
    let model = GitPanelRemoteSyncModel(
      context: context, availability: stale, hasTrackingAuthority: false,
      projection: nil)

    XCTAssertTrue(model.controls.allSatisfy { !$0.isEnabled })
    XCTAssertTrue(
      model.controls.allSatisfy {
        $0.unavailableReason == "Refresh Git before starting this action."
      })
  }

  func testAttachedTrackingIdentityKeepsPushAcrossTemporaryUnavailability() throws {
    let context = context(
      branches: try attachedBranches(remote: "team"),
      remotes: [try GitRemoteName("team")])
    let reasons: [GitRemoteSyncUnavailableReason] = [
      .busy, .staleAuthority, .unresolvedOutcome,
    ]

    for reason in reasons {
      let model = GitPanelRemoteSyncModel(
        context: context,
        availability: unavailableAvailability(reason),
        hasTrackingAuthority: true,
        projection: nil)

      XCTAssertEqual(model.pushOrPublish.title, "Push", "Reason: \(reason)")
      XCTAssertEqual(model.pushOrPublish.actionID, "git.push", "Reason: \(reason)")
    }
  }

  func testUnpublishedIdentityKeepsPublishAcrossTemporaryUnavailability() throws {
    let context = context(
      branches: try localBranches(), remotes: [try GitRemoteName("team")])

    let model = GitPanelRemoteSyncModel(
      context: context,
      availability: unavailableAvailability(.busy),
      hasTrackingAuthority: false,
      projection: nil)

    XCTAssertEqual(model.pushOrPublish.title, "Publish")
    XCTAssertEqual(model.pushOrPublish.actionID, "git.publish")
  }

  func testMismatchedGenerationDoesNotLeakOutcomeIntoNewContext() throws {
    let repositoryID = GitRepositoryID(root: "/repo")
    let stale = GitPanelRemoteSyncProjection(
      contextGeneration: 1,
      projection: GitRemoteSyncProjection(
        repositoryID: repositoryID, lastInlineOutcome: .unresolved))
    let model = GitPanelRemoteSyncModel(
      context: context(
        branches: try localBranches(), remotes: [try GitRemoteName("team")],
        generation: 3),
      projection: stale)

    XCTAssertNil(model.outcomeTitle)
    XCTAssertNil(model.outcomeDetail)
    XCTAssertNotNil(model.pushOrPublish.request)
  }

  func testUnresolvedProjectionBlocksOutgoingActionAndRequiresExactFetch() throws {
    let team = try GitRemoteName("team")
    let other = try GitRemoteName("other")
    let repositoryID = GitRepositoryID(root: "/repo")
    let projection = GitPanelRemoteSyncProjection(
      contextGeneration: 1,
      projection: GitRemoteSyncProjection(
        repositoryID: repositoryID, lastInlineOutcome: .unresolved,
        unresolvedBlock: GitRemoteSyncUnresolvedBlock(
          repositoryID: repositoryID, remoteName: team, action: .publish)))
    let model = GitPanelRemoteSyncModel(
      context: context(
        branches: try localBranches(), remotes: [other, team]),
      projection: projection)

    XCTAssertEqual(model.fetch.request, ActionRequest(id: "git.fetch"))
    XCTAssertTrue(model.fetch.help.contains("team"))
    XCTAssertNil(model.pushOrPublish.request)
    XCTAssertEqual(
      model.pushOrPublish.unavailableReason,
      "Fetch the affected remote before another push or publish.")
    XCTAssertEqual(model.outcomeTitle, "The remote result could not be confirmed.")
  }

  func testSuccessfulOutcomeIsSilentAndEveryFailureHasConciseCopy() throws {
    let outcomes: [(GitRemoteSyncOutcome, String?)] = [
      (.succeeded, nil),
      (.notApplied(.rejected), "Remote operation was rejected."),
      (.authenticationRequired, "Authentication is required."),
      (.needsUserAction, "The operation needs your attention."),
      (.cancelled, "Remote operation cancelled."),
      (.timedOut, "Remote operation timed out."),
      (.stale, "Repository state changed before the operation could continue."),
      (.unresolved, "The remote result could not be confirmed."),
    ]
    let repositoryID = GitRepositoryID(root: "/repo")
    for (outcome, title) in outcomes {
      let projection = GitPanelRemoteSyncProjection(
        contextGeneration: 1,
        projection: GitRemoteSyncProjection(
          repositoryID: repositoryID, lastInlineOutcome: outcome))
      let model = GitPanelRemoteSyncModel(
        context: context(
          branches: try localBranches(), remotes: [try GitRemoteName("team")]),
        projection: projection)
      XCTAssertEqual(model.outcomeTitle, title)
    }
  }

  func testRejectedCopyDoesNotOfferAutomaticRecovery() throws {
    let repositoryID = GitRepositoryID(root: "/repo")
    let model = GitPanelRemoteSyncModel(
      context: context(
        branches: try localBranches(), remotes: [try GitRemoteName("team")]),
      projection: GitPanelRemoteSyncProjection(
        contextGeneration: 1,
        projection: GitRemoteSyncProjection(
          repositoryID: repositoryID,
          lastInlineOutcome: .notApplied(.rejected))))

    let detail = try XCTUnwrap(model.outcomeDetail)
    XCTAssertTrue(detail.contains("Inspect the remote or hook output"))
    XCTAssertFalse(detail.localizedCaseInsensitiveContains("retry"))
    XCTAssertFalse(detail.localizedCaseInsensitiveContains("force"))
    XCTAssertFalse(detail.localizedCaseInsensitiveContains("publish"))
  }

  func testOutcomeDetailUsesOperationSpecificDiagnosticCopy() throws {
    let repositoryID = GitRepositoryID(root: "/repo")
    let remote = try GitRemoteName("team")
    let cases: [(GitRemoteSyncAction, GitRemoteSyncOutcome, String, String)] = [
      (
        .fetch(remote), .notApplied(.rejected), "git_remote_sync_failed",
        "Inspect the remote or hook output before taking another action."
      ),
      (
        .pull, .needsUserAction, "git_remote_pull_needs_user_action",
        "Complete or abort the current merge or rebase in Git."
      ),
      (
        .push, .notApplied(.rejected), "git_remote_push_destination_absent",
        "Inspect the intended remote branch and upstream, then restore them explicitly outside this action."
      ),
      (
        .push, .notApplied(.rejected), "git_remote_push_non_fast_forward",
        "Fetch the remote changes and integrate them into the local branch before pushing again."
      ),
      (
        .publish(remote), .notApplied(.rejected), "git_remote_push_non_fast_forward",
        "Fetch the remote changes and integrate them into the local branch before pushing again."
      ),
      (
        .push, .notApplied(.rejected), "git_remote_push_rejected",
        "Inspect remote protection or hook output before taking another action."
      ),
      (
        .push, .authenticationRequired, "git_remote_authentication_required",
        "Check the configured Git credential helper or askpass integration."
      ),
      (
        .push, .unresolved, "git_remote_push_unresolved",
        "Fetch the affected exact remote to establish remote truth."
      ),
      (
        .push, .needsUserAction, "git_remote_refresh_reconciliation_failed",
        "The remote outcome was recorded, but refreshed local truth requires attention."
      ),
    ]
    for (action, outcome, code, expected) in cases {
      let model = GitPanelRemoteSyncModel(
        context: context(
          branches: try localBranches(), remotes: [remote]),
        projection: GitPanelRemoteSyncProjection(
          contextGeneration: 1,
          projection: GitRemoteSyncProjection(
            repositoryID: repositoryID, lastInlineOutcome: outcome,
            lastInlineAction: action, lastInlineDiagnosticCode: code,
            lastInlineDiagnosticMessage: "Service detail.")))

      XCTAssertEqual(model.outcomeDetail, expected, code)
      XCTAssertFalse(expected.localizedCaseInsensitiveContains("retry"), code)
      XCTAssertFalse(expected.localizedCaseInsensitiveContains("force"), code)
      XCTAssertFalse(expected.localizedCaseInsensitiveContains("publish"), code)
    }
  }

  func testGitPanelModelAddsRemoteRowWithoutReplacingExistingHeaderActions() throws {
    let context = context(
      branches: try attachedBranches(remote: "team"),
      remotes: [try GitRemoteName("team")], ahead: 2, behind: 1)
    let panel = GitPanelModel(
      state: .resolved(context),
      transient: GitPanelTransientState(
        remoteSyncAvailability: testRemoteAvailability(context: context, projection: nil),
        remoteSyncHasTrackingAuthority: true))

    XCTAssertEqual(panel.branchTitle, "main")
    XCTAssertEqual(panel.aheadCount, 2)
    XCTAssertEqual(panel.behindCount, 1)
    XCTAssertEqual(panel.remoteSync?.controls.map(\.title), ["Fetch", "Pull 1", "Push 2"])
    XCTAssertTrue(panel.visibleActionIDs.contains("git.refresh"))
    XCTAssertTrue(panel.visibleActionIDs.contains("git.fetch"))
    XCTAssertTrue(panel.visibleActionIDs.contains("git.pull"))
    XCTAssertTrue(panel.visibleActionIDs.contains("git.push"))
    XCTAssertFalse(panel.visibleActionIDs.contains("git.sync"))
  }

  func testPickerOpeningDoesNotDispatchAndEveryControlHasAccessibleHelp() throws {
    let remotes = try ["--all", "-evil"].map(GitRemoteName.init)
    let model = GitPanelRemoteSyncModel(
      context: context(branches: try localBranches(), remotes: remotes),
      projection: nil)

    XCTAssertEqual(model.activation(for: model.fetch), .presentPicker(.fetch))
    XCTAssertEqual(
      model.activation(for: model.pull),
      .unavailable("No exact upstream is configured for this branch."))
    XCTAssertTrue(model.controls.allSatisfy { !$0.help.isEmpty })
    XCTAssertEqual(
      model.controls.map(\.accessibilityIdentifier),
      ["git.remote.fetch", "git.remote.pull", "git.remote.publish"])
  }

  func testPointerAndKeyboardUseTheSameTypedActivation() throws {
    let model = GitPanelRemoteSyncModel(
      context: context(
        branches: try attachedBranches(remote: "team"),
        remotes: [try GitRemoteName("team")]),
      projection: nil)

    let pointerActivation = model.activation(for: model.pushOrPublish)
    let keyboardActivation = model.activation(for: model.pushOrPublish)
    XCTAssertEqual(pointerActivation, keyboardActivation)
    XCTAssertEqual(pointerActivation, .dispatch(ActionRequest(id: "git.push")))
  }

  private func context(
    branches: [GitBranchEntry],
    remotes: [GitRemoteName],
    ahead: Int = 0,
    behind: Int = 0,
    generation: Int = 1,
    currentName: String? = "main",
    isDetached: Bool = false,
    upstreamRemoteName: GitRemoteName? = nil
  ) -> GitFocusedRepoContext {
    let repositoryID = GitRepositoryID(root: "/repo")
    let current = branches.first { $0.kind == .local && $0.isCurrent }
    let tracking = current.flatMap { local in
      branches.first { $0.kind == .remoteTracking && $0.fullRefName == local.upstreamFullRefName }
    }
    let exactRemoteName =
      upstreamRemoteName ?? tracking?.remoteName.flatMap { try? GitRemoteName($0) }
    let trackingRef = current?.upstreamFullRefName.flatMap { try? GitFullRef($0) }
    return GitFocusedRepoContext(
      workspaceID: "workspace", workspaceTabID: "tab", sourcePaneContentID: "pane",
      sourcePaneTitle: "Terminal", sourcePaneIndex: 0, localCWD: "/repo",
      cwdSource: .shellReported, repositoryID: repositoryID, repoRoot: "/repo",
      pathKind: .directory,
      snapshot: GitRepositorySnapshot(
        repositoryID: repositoryID, displayName: "repo",
        branch: GitBranchSnapshot(
          currentName: currentName, upstreamName: current?.upstreamDisplayName,
          upstreamRemoteName: exactRemoteName,
          upstreamRemoteFullRef: exactRemoteName == nil ? nil : try? GitFullRef("refs/heads/main"),
          upstreamTrackingFullRef: trackingRef,
          upstreamTrackingObjectID: tracking?.objectID, aheadCount: ahead,
          behindCount: behind, isDetached: isDetached),
        branches: branches, configuredRemoteNames: remotes,
        availability: GitRepositoryAvailability(state: .available)),
      resolvedAt: .distantPast, requestID: GitRequestID("request"),
      contextGeneration: generation)
  }

  private func attachedBranches(remote: String) throws -> [GitBranchEntry] {
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let trackingRef = "refs/remotes/\(remote)/main"
    return [
      GitBranchEntry(
        fullRefName: "refs/heads/main", displayName: "main", kind: .local,
        objectID: objectID, upstreamFullRefName: trackingRef,
        upstreamDisplayName: "\(remote)/main", isCurrent: true),
      GitBranchEntry(
        fullRefName: trackingRef, displayName: "main", kind: .remoteTracking,
        objectID: objectID, remoteName: remote),
    ]
  }

  private func localBranches(upstreamRemote: String? = nil) throws -> [GitBranchEntry] {
    let upstream = upstreamRemote.map { "refs/remotes/\($0)/main" }
    return [
      GitBranchEntry(
        fullRefName: "refs/heads/main", displayName: "main", kind: .local,
        objectID: try GitObjectID(String(repeating: "a", count: 40)),
        upstreamFullRefName: upstream,
        upstreamDisplayName: upstreamRemote.map { "\($0)/main" }, isCurrent: true)
    ]
  }

}

extension GitPanelRemoteSyncModel {
  fileprivate init(context: GitFocusedRepoContext, projection: GitPanelRemoteSyncProjection?) {
    self.init(
      context: context,
      availability: testRemoteAvailability(context: context, projection: projection),
      hasTrackingAuthority: context.snapshot?.branch.upstreamRemoteName != nil,
      projection: projection)
  }
}

private func testRemoteAvailability(
  context: GitFocusedRepoContext,
  projection: GitPanelRemoteSyncProjection?
) -> GitRemoteSyncActionAvailability {
  guard let snapshot = context.snapshot else {
    return GitRemoteSyncPolicy.availability(for: .noRepository)
  }
  let current = snapshot.branches.first { $0.kind == .local && $0.isCurrent }
  let upstream = current.flatMap { local -> GitRemoteSyncUpstream? in
    guard let remote = snapshot.branch.upstreamRemoteName,
      let remoteRef = snapshot.branch.upstreamRemoteFullRef,
      local.upstreamFullRefName == snapshot.branch.upstreamTrackingFullRef?.rawValue
    else { return nil }
    return GitRemoteSyncUpstream(
      remoteName: remote, remoteFullRef: remoteRef,
      remoteTrackingFullRef: snapshot.branch.upstreamTrackingFullRef,
      remoteTrackingObjectID: snapshot.branch.upstreamTrackingObjectID)
  }
  let authority = GitRemoteSyncCachedAuthority(
    repositoryID: context.repositoryID, contextGeneration: context.contextGeneration,
    localFullRef: current.flatMap { try? GitFullRef($0.fullRefName) },
    localObjectID: current?.objectID,
    configuredRemoteNames: snapshot.configuredRemoteNames, upstream: upstream,
    aheadCount: snapshot.branch.aheadCount, behindCount: snapshot.branch.behindCount)
  let acceptedProjection = projection.flatMap {
    $0.contextGeneration == context.contextGeneration
      && $0.projection.repositoryID == context.repositoryID ? $0.projection : nil
  }
  let isStale =
    snapshot.availability.state != .available
    || snapshot.repositoryID != context.repositoryID
    || (current?.upstreamFullRefName != nil && upstream == nil)
    || (snapshot.branch.currentName != nil && current == nil)
  return GitRemoteSyncPolicy.availability(
    for: .localRepository(
      authority, isBusy: acceptedProjection?.pending != nil,
      isAuthorityStale: isStale,
      unresolvedBlock: acceptedProjection?.unresolvedBlock))
}

private func unavailableAvailability(
  _ reason: GitRemoteSyncUnavailableReason
) -> GitRemoteSyncActionAvailability {
  GitRemoteSyncActionAvailability(
    fetch: .unavailable(reason), pull: .unavailable(reason),
    push: .unavailable(reason), publish: .unavailable(reason))
}
