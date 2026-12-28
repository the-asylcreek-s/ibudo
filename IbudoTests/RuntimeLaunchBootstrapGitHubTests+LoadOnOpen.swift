import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapGitHubTests {
  func testOpeningWithoutBindingLoadsListOnceWithoutManualSync() async throws {
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: false, cached: nil, freshList: [])

    let first = await fixture.open()
    XCTAssertEqual(first, .succeeded)
    try await fixture.waitForAcceptedList()
    let repeated = await fixture.open()
    let repeatedAgain = await fixture.open()

    XCTAssertEqual([repeated, repeatedAgain], [.succeeded, .succeeded])
    let listReads = await fixture.listProbe.readCount()
    XCTAssertEqual(listReads, 1)
    let boundRepositoryID = await fixture.store.model(for: fixture.localRepositoryID)?.binding
      .repositoryID
    XCTAssertEqual(boundRepositoryID, fixture.repositoryID)
  }

  func testStaleCachedListKeepsRowsWhileRefreshingOnce() async throws {
    let cached = try Self.pullRequest(
      repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository"),
      number: 7)
    let fresh = try Self.pullRequest(
      repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository"),
      number: 8)
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: GitHubCachedProjection(value: [cached], freshness: .stale),
      freshList: [fresh], suspendsList: true)

    let opened = await fixture.open()
    try await fixture.listProbe.waitUntilStarted()

    XCTAssertEqual(opened, .succeeded)
    let refreshing = await fixture.store.model(for: fixture.localRepositoryID)?.lists[.initial]
    XCTAssertEqual(refreshing?.value, [cached])
    XCTAssertEqual(refreshing?.refreshState, .pending)
    _ = await fixture.open()
    await fixture.listProbe.release()
    try await fixture.waitForAcceptedList()
    _ = await fixture.open()

    let refreshed = await fixture.store.model(for: fixture.localRepositoryID)?.lists[.initial]
    XCTAssertEqual(refreshed?.value, [fresh])
    let listReads = await fixture.listProbe.readCount()
    XCTAssertEqual(listReads, 1)
  }

  func testAuthenticationFailureDoesNotRetryResolvingOnReopen() async throws {
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: false, cached: nil, freshList: [], resolveError: .authenticationRequired(candidateHost: nil))

    let first = await fixture.open()
    let second = await fixture.open()

    XCTAssertEqual(first, .unavailable(GitHubWorkflowCoordinator.readUnavailable()))
    XCTAssertEqual(second, .unavailable(GitHubWorkflowCoordinator.readUnavailable()))
    let resolveReads = await fixture.resolveProbe.readCount()
    XCTAssertEqual(resolveReads, 1)
    let listReads = await fixture.listProbe.readCount()
    XCTAssertEqual(listReads, 0)
  }

  func testRefreshReadsTheListWhenTheCurrentBranchCannotBeRead() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      headError: .repositoryUnresolved, checkProbe: GitHubCheckReadProbe())

    let refreshed = await fixture.coordinator.refresh(targetID: fixture.targetID)

    XCTAssertEqual(refreshed, .succeeded)
    XCTAssertEqual(try fixture.panel().rows.count, 1)
  }

  func testFailedListWithoutRowsIsNotReadAgainWithinTheSameLook() async throws {
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [], listError: .malformedOutput)

    _ = await fixture.open()
    try await fixture.waitForList { $0?.lastError != nil }
    _ = await fixture.open()

    let listReads = await fixture.listProbe.readCount()
    XCTAssertEqual(listReads, 1)
  }

  func testAFailedBackgroundReadLeavesTheShownRowsAlone() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      checkProbe: GitHubCheckReadProbe(), currentProbe: GitHubCurrentQueryProbe())
    _ = await fixture.open()
    try await fixture.waitForCheckReads(1)

    await fixture.listProbe.failing(.unreachable)
    fixture.rewindLastLook()
    _ = await fixture.open()
    try await fixture.waitForList { $0?.lastError == .unreachable }
    await fixture.coordinator.reproject(targetID: fixture.targetID)
    var panel = try fixture.panel()
    XCTAssertEqual(panel.rows.count, 1)
    XCTAssertNil(panel.listMessage)
    XCTAssertNil(panel.statusMessage)

    // Only the user can sign in again, so this one is not kept quiet.
    await fixture.listProbe.failing(.authenticationRequired(candidateHost: nil))
    fixture.rewindLastLook()
    _ = await fixture.open()
    try await fixture.waitForList { $0?.lastError == .authenticationRequired }
    await fixture.coordinator.reproject(targetID: fixture.targetID)
    XCTAssertNotNil(try fixture.panel().listMessage)

    // The refresh after a merge or close is a background read too.
    await fixture.listProbe.failing(.unreachable)
    await fixture.metadataProbe.failing(.unreachable)
    _ = await fixture.coordinator.refresh(targetID: fixture.targetID, recoverUnfinished: false)
    XCTAssertNil(try fixture.panel().statusMessage)

    // Refresh was asked for, so it says why nothing changed.
    _ = await fixture.coordinator.refresh(targetID: fixture.targetID)
    panel = try fixture.panel()
    XCTAssertEqual(panel.rows.count, 1)
    XCTAssertEqual(panel.statusMessage, "Could not reach GitHub. Sync to retry.")

    await fixture.listProbe.failing(nil)
    await fixture.metadataProbe.failing(nil)
    // The rows do not wait for the repository details that failed earlier.
    await fixture.listProbe.returning([])
    await fixture.metadataProbe.duringRead {
      XCTAssertEqual(try? fixture.panel().rows.count, 0)
    }
    _ = await fixture.coordinator.refresh(targetID: fixture.targetID, recoverUnfinished: false)
    XCTAssertNil(try fixture.panel().statusMessage)
  }

  func testAPushThatReachesGitHubClearsAFailedRefresh() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      checkProbe: GitHubCheckReadProbe(), currentProbe: GitHubCurrentQueryProbe())
    _ = await fixture.open()
    try await fixture.waitForCheckReads(1)
    await fixture.listProbe.failing(.unreachable)
    _ = await fixture.coordinator.refresh(targetID: fixture.targetID)
    XCTAssertNotNil(try fixture.panel().statusMessage)

    await fixture.listProbe.failing(nil)
    fixture.focused.replaceStateForTesting(.resolved(fixture.context))
    await fixture.coordinator.refreshAfterGitRemoteSync(
      localRepositoryID: fixture.localRepositoryID, effect: .currentBranchAndLists)

    XCTAssertNil(try fixture.panel().statusMessage)
    XCTAssertTrue(try fixture.panel().showsCreate)
  }

  /// Reading the checks of a long list takes seconds, and the rows are already up to date by then.
  func testARefreshThatReachesGitHubClearsTheMessageBeforeReadingChecks() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let checkProbe = GitHubCheckReadProbe()
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      checkProbe: checkProbe, currentProbe: GitHubCurrentQueryProbe())
    _ = await fixture.open()
    try await fixture.waitForCheckReads(1)
    await fixture.listProbe.failing(.unreachable)
    _ = await fixture.coordinator.refresh(targetID: fixture.targetID)
    XCTAssertNotNil(try fixture.panel().statusMessage)

    await fixture.listProbe.failing(nil)
    await checkProbe.duringRead { XCTAssertNil(try? fixture.panel().statusMessage) }
    _ = await fixture.coordinator.refresh(targetID: fixture.targetID)
    try await fixture.waitForCheckReads(2)
  }

  /// A branch made from another one tracks it, and so finds the other one's pull request.
  func testOnlyTheCheckedOutBranchOffersNoCheckout() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    for (headRefName, isCurrent) in [("main", true), ("parent", false)] {
      let pullRequest = try Self.pullRequest(repositoryID: repositoryID, headRefName: headRefName)
      let currentProbe = GitHubCurrentQueryProbe()
      await currentProbe.setResult(pullRequest)
      let fixture = try await makeLoadOnOpenFixture(
        savedBinding: true, cached: nil, freshList: [pullRequest],
        checkProbe: GitHubCheckReadProbe(), currentProbe: currentProbe)
      XCTAssertEqual(fixture.context.snapshot?.branch.currentName, "main")
      fixture.focused.replaceStateForTesting(.resolved(fixture.context))
      _ = await fixture.open()
      try await fixture.waitForCheckReads(1)
      _ = await fixture.coordinator.refreshCapturedCurrentPullRequest(targetID: fixture.targetID)
      await fixture.coordinator.reproject(targetID: fixture.targetID)

      let row = try XCTUnwrap(fixture.panel().rows.first)
      XCTAssertEqual(row.isCurrent, isCurrent, headRefName)
      XCTAssertEqual(
        row.actionIDs.contains("github.checkout_pull_request"), !isCurrent, headRefName)
    }
  }

  /// The last branch stays selected until the new one's target is ready.
  func testABranchSwitchHidesThePullRequestsOfTheLastBranch() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil,
      freshList: [try Self.pullRequest(repositoryID: repositoryID, headRefName: "main")],
      checkProbe: GitHubCheckReadProbe())
    fixture.focused.replaceStateForTesting(.resolved(fixture.context))
    _ = await fixture.coordinator.selectPullRequestList(
      targetID: fixture.targetID, filter: .all, showsCurrentBranch: true)
    try await fixture.waitForCheckReads(1)
    await fixture.coordinator.reproject(targetID: fixture.targetID)
    XCTAssertEqual(try fixture.panel().rows.count, 1)

    let switched = Self.gitContext(
      localRepositoryID: fixture.localRepositoryID, tabID: fixture.context.workspaceTabID,
      generation: 2)
    XCTAssertEqual(switched.snapshot?.branch.currentName, "feature")
    fixture.focused.replaceStateForTesting(.resolved(switched))
    XCTAssertEqual(try fixture.panel().rows, [])
    XCTAssertEqual(try fixture.panel().listMessage, "Loading pull requests…")
  }

  /// The owner of a forwarded checkout resolves its repository again for every read of the branch.
  func testAForwardedRepositoryThatFailsToResolveAgainStaysOnScreen() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      checkProbe: GitHubCheckReadProbe(), forwardedMethods: ServerGitHubService.listMethods)
    _ = await fixture.open()
    try await fixture.waitForCheckReads(1)

    await fixture.resolveProbe.failing(.unreachable)
    let refreshed = await fixture.coordinator.refreshCapturedCurrentPullRequest(
      targetID: fixture.targetID)
    XCTAssertFalse(refreshed)
    await fixture.coordinator.reproject(targetID: fixture.targetID)
    XCTAssertNil(try fixture.panel().statusMessage)

    _ = await fixture.coordinator.refresh(targetID: fixture.targetID)
    XCTAssertEqual(
      try fixture.panel().statusMessage, "Could not reach GitHub. Sync to retry.")
  }

  func testReopeningAListWithPendingChecksRereadsThemOnce() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let checkProbe = GitHubCheckReadProbe(counts: try GitHubCheckCounts(pending: 1))
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      checkProbe: checkProbe)

    _ = await fixture.open()
    try await fixture.waitForCheckReads(1)
    // Past the shared look, so only the payload keeps the poll off the list.
    fixture.rewindLastLook()
    _ = await fixture.open(onlyUnsettled: true)
    try await fixture.waitForCheckReads(2)

    let listReads = await fixture.listProbe.readCount()
    XCTAssertEqual(listReads, 1)
  }

  func testReopeningAfterTheSharedLookReadsTheListAndSettledChecksAgain() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      checkProbe: GitHubCheckReadProbe())

    _ = await fixture.open()
    try await fixture.waitForCheckReads(1)
    fixture.rewindLastLook()
    _ = await fixture.open()
    try await fixture.waitForCheckReads(2)

    let listReads = await fixture.listProbe.readCount()
    XCTAssertEqual(listReads, 2)
  }

  func testRereadingAnUnchangedListKeepsTheSameRowTargets() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      checkProbe: GitHubCheckReadProbe())
    _ = await fixture.open()
    try await fixture.waitForCheckReads(1)
    await fixture.coordinator.reproject(targetID: fixture.targetID)
    let targetIDs = Set(fixture.coordinator.targets.keys)

    await fixture.coordinator.reproject(targetID: fixture.targetID)

    XCTAssertGreaterThan(targetIDs.count, 1)
    XCTAssertEqual(Set(fixture.coordinator.targets.keys), targetIDs)
  }

  func testARestoredRepositoryReadsItsDefaultBranchOnceBesideTheList() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      checkProbe: GitHubCheckReadProbe())

    _ = await fixture.open()
    try await fixture.waitForCheckReads(1)
    try await fixture.waitForDefaultBranch("main")
    fixture.rewindLastLook()
    _ = await fixture.open()
    // The repository is read beside the checks, so the second look has got that far.
    try await fixture.waitForCheckReads(2)
    for _ in 0..<50 { await Task.yield() }

    let resolveReads = await fixture.resolveProbe.readCount()
    XCTAssertEqual(resolveReads, 1)
  }

  func testRefreshFollowsACheckoutToItsNewRepository() async throws {
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [], checkProbe: GitHubCheckReadProbe())
    _ = await fixture.open()
    try await fixture.waitForAcceptedList()
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repository")
    await fixture.resolveProbe.moving(to: fork)

    let result = await fixture.coordinator.refresh(targetID: fixture.targetID)

    XCTAssertEqual(result, .succeeded)
    try await fixture.waitForRows(of: fork)
    XCTAssertEqual(try fixture.panel().rows.map(\.id.repositoryID), [fork])
  }

  /// The saved repository can be out of date. A forwarded owner refuses to list it at all.
  func testARestoredRepositoryIsFollowedToTheOneItsRemoteNames() async throws {
    for listError in [nil, GitHubServiceError.repositoryUnresolved] {
      let fixture = try await makeLoadOnOpenFixture(
        savedBinding: true, cached: nil, freshList: [], listError: listError,
        checkProbe: GitHubCheckReadProbe())
      let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repository")
      await fixture.resolveProbe.moving(to: fork)

      _ = await fixture.open()

      try await fixture.waitForRows(of: fork)
    }
  }

  func testAChangedRemoteIsFollowedWhileThePanelIsOpen() async throws {
    GitHubWorkflowCoordinator.configSettleDelayForTesting = .milliseconds(5)
    defer { GitHubWorkflowCoordinator.configSettleDelayForTesting = nil }
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [], checkProbe: GitHubCheckReadProbe())
    _ = await fixture.open()
    try await fixture.waitForDefaultBranch("main")
    let resolvesBefore = await fixture.resolveProbe.readCount()
    let listsBefore = await fixture.listProbe.readCount()

    // Another worktree's rebase writes in bursts and changes no remote.
    for _ in 1...5 { fixture.coordinator.gitConfigChanged(in: fixture.localRepositoryID) }
    await fixture.coordinator.configReads[fixture.localRepositoryID]?.value
    let resolvesAfter = await fixture.resolveProbe.readCount()
    let listsAfter = await fixture.listProbe.readCount()
    XCTAssertEqual(resolvesAfter, resolvesBefore + 1)
    XCTAssertEqual(listsAfter, listsBefore)

    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repository")
    await fixture.resolveProbe.moving(to: fork)
    fixture.coordinator.gitConfigChanged(in: fixture.localRepositoryID)
    try await fixture.waitForRows(of: fork)
  }

  func testAChangedRemoteThatCouldNotBeLookedUpIsFollowedAtTheNextLook() async throws {
    GitHubWorkflowCoordinator.configSettleDelayForTesting = .milliseconds(5)
    defer { GitHubWorkflowCoordinator.configSettleDelayForTesting = nil }
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repository")
    let writes: [[(GitHubServiceError, String?)]] = [
      [(.unreachable, nil)],
      // A wrong address, then the right one while GitHub cannot be reached.
      [
        (.repositoryUnresolved, "GitHub repository could not be resolved."),
        (.unreachable, "Could not reach GitHub. Sync to retry."),
      ],
    ]
    for failures in writes {
      let fixture = try await makeLoadOnOpenFixture(
        savedBinding: true, cached: nil, freshList: [], checkProbe: GitHubCheckReadProbe())
      _ = await fixture.open()
      try await fixture.waitForDefaultBranch("main")
      await fixture.resolveProbe.moving(to: fork)
      for (error, message) in failures {
        await fixture.resolveProbe.failing(error)
        fixture.coordinator.gitConfigChanged(in: fixture.localRepositoryID)
        await fixture.coordinator.configReads[fixture.localRepositoryID]?.value
        XCTAssertEqual(try fixture.panel().statusMessage, message)
      }
      XCTAssertNotNil(try fixture.panel().loadOnOpenRequest)

      await fixture.resolveProbe.failing(nil)
      fixture.rewindLastLook()
      _ = await fixture.open()
      try await fixture.waitForRows(of: fork)
      XCTAssertNil(try fixture.panel().statusMessage)
    }
  }

  func testACorrectedRemoteClearsTheMessageWhateverElseReadsTheRepository() async throws {
    GitHubWorkflowCoordinator.configSettleDelayForTesting = .milliseconds(5)
    defer { GitHubWorkflowCoordinator.configSettleDelayForTesting = nil }
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [], checkProbe: GitHubCheckReadProbe())
    _ = await fixture.open()
    try await fixture.waitForDefaultBranch("main")
    func change(_ error: GitHubServiceError?) async {
      await fixture.resolveProbe.failing(error)
      fixture.coordinator.gitConfigChanged(in: fixture.localRepositoryID)
      await fixture.coordinator.configReads[fixture.localRepositoryID]?.value
    }
    await change(.repositoryUnresolved)
    XCTAssertNotNil(try fixture.panel().statusMessage)

    // The details were asked for while the remote was wrong, and answer last.
    let held = await fixture.store.model(for: fixture.localRepositoryID)?.binding
    let read = await fixture.store.beginMetadataRead(binding: try XCTUnwrap(held))
    await change(nil)
    await fixture.store.failMetadata(.repositoryUnresolved, for: try XCTUnwrap(read))
    await fixture.coordinator.reproject(targetID: fixture.targetID)
    XCTAssertNil(try fixture.panel().statusMessage)

    // Another pane of the repository takes the focus during the lookup.
    await change(.repositoryUnresolved)
    let coordinator = fixture.coordinator
    let focused = Self.gitContext(
      localRepositoryID: fixture.localRepositoryID, tabID: fixture.context.workspaceTabID,
      generation: fixture.context.contextGeneration + 1)
    await fixture.resolveProbe.duringRead {
      _ = await coordinator.waitUntilTargetReady(coordinator.captureLocalContext(focused))
    }
    await change(nil)
    XCTAssertNil(coordinator.accessFailures[fixture.localRepositoryID])
  }

  func testARepositoryLookedUpBeforeAConfigWriteIsNotFollowed() async throws {
    GitHubWorkflowCoordinator.configSettleDelayForTesting = .milliseconds(5)
    defer { GitHubWorkflowCoordinator.configSettleDelayForTesting = nil }
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [], checkProbe: GitHubCheckReadProbe())
    _ = await fixture.open()
    try await fixture.waitForDefaultBranch("main")
    let coordinator = fixture.coordinator
    let checkout = fixture.localRepositoryID
    await fixture.resolveProbe.moving(
      to: try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repository"))
    await fixture.resolveProbe.duringRead {
      GitHubWorkflowCoordinator.configSettleDelayForTesting = .seconds(60)
      coordinator.gitConfigChanged(in: checkout)
    }

    coordinator.gitConfigChanged(in: checkout)
    await coordinator.configReads[checkout]?.value

    let binding = await fixture.store.model(for: checkout)?.binding
    XCTAssertEqual(binding?.repositoryID, fixture.repositoryID)
    coordinator.configReads[checkout]?.cancel()
  }

  func testAConfigWriteDuringTheFirstLookupIsReadAfterIt() async throws {
    GitHubWorkflowCoordinator.configSettleDelayForTesting = .milliseconds(5)
    defer { GitHubWorkflowCoordinator.configSettleDelayForTesting = nil }
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: false, cached: nil, freshList: [], checkProbe: GitHubCheckReadProbe())
    let coordinator = fixture.coordinator
    let checkout = fixture.localRepositoryID
    var openedBeforeSecondLookup = false
    await fixture.resolveProbe.duringRead {
      guard coordinator.configWrites[checkout] == nil else {
        openedBeforeSecondLookup = coordinator.targets[fixture.targetID]?.binding != nil
        return
      }
      coordinator.gitConfigChanged(in: checkout)
      // Its own read does nothing while the checkout has no repository.
      coordinator.configReads[checkout]?.cancel()
    }

    _ = await fixture.open()
    await coordinator.configReads[checkout]?.value

    let lookups = await fixture.resolveProbe.readCount()
    XCTAssertEqual(lookups, 2)
    XCTAssertTrue(openedBeforeSecondLookup, "opening the list does not wait for a second lookup")
  }

  func testARemoteThatStartsToNameARepositoryIsReadWithoutRefresh() async throws {
    GitHubWorkflowCoordinator.configSettleDelayForTesting = .milliseconds(5)
    defer { GitHubWorkflowCoordinator.configSettleDelayForTesting = nil }
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: false, cached: nil, freshList: [], resolveError: .repositoryUnresolved,
      checkProbe: GitHubCheckReadProbe())
    _ = await fixture.open()
    XCTAssertEqual(try fixture.panel().rows.count, 0)
    await fixture.leaveClosedTabs()

    // A config write that names no repository either leaves nothing behind.
    fixture.coordinator.gitConfigChanged(in: fixture.localRepositoryID)
    await fixture.coordinator.configReads[fixture.localRepositoryID]?.value
    let activity = try fixture.runtime.activityEventStore.recent(limit: 20).map(\.draft.actionID)
    XCTAssertFalse(activity.contains("github.refresh_pull_requests"))

    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repository")
    await fixture.resolveProbe.failing(nil)
    await fixture.resolveProbe.moving(to: fork)
    fixture.coordinator.gitConfigChanged(in: fixture.localRepositoryID)

    try await fixture.waitForRows(of: fork)
    let binding = await fixture.store.model(for: fixture.localRepositoryID)?.binding
    XCTAssertEqual(binding?.contextGeneration, fixture.context.contextGeneration)
  }

  func testARemoteAddedJustBeforeAnotherTabIsShownIsRead() async throws {
    GitHubWorkflowCoordinator.configSettleDelayForTesting = .milliseconds(5)
    defer { GitHubWorkflowCoordinator.configSettleDelayForTesting = nil }
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: false, cached: nil, freshList: [], resolveError: .repositoryUnresolved,
      checkProbe: GitHubCheckReadProbe())
    _ = await fixture.open()
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repository")
    await fixture.resolveProbe.failing(nil)
    await fixture.resolveProbe.moving(to: fork)

    fixture.coordinator.gitConfigChanged(in: fixture.localRepositoryID)
    fixture.runtime.gitFocusedRepoRuntimeStore.followedWorkspaceTabID = "another-tab"

    try await fixture.waitForRows(of: fork)
  }

  func testAChangedRemoteIsFollowedDuringARefresh() async throws {
    GitHubWorkflowCoordinator.configSettleDelayForTesting = .milliseconds(5)
    defer { GitHubWorkflowCoordinator.configSettleDelayForTesting = nil }
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [], suspendsList: true,
      checkProbe: GitHubCheckReadProbe())
    let refresh = Task { await fixture.coordinator.refresh(targetID: fixture.targetID) }
    try await fixture.listProbe.waitUntilStarted()
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repository")
    await fixture.resolveProbe.moving(to: fork)

    fixture.coordinator.gitConfigChanged(in: fixture.localRepositoryID)
    await fixture.coordinator.configReads[fixture.localRepositoryID]?.value

    try await fixture.listProbe.waitUntilRead(fork)
    await fixture.listProbe.release()
    _ = await refresh.value
  }

  func testEveryTabOnACheckoutFollowsItsNewRepository() async throws {
    GitHubWorkflowCoordinator.configSettleDelayForTesting = .milliseconds(5)
    defer { GitHubWorkflowCoordinator.configSettleDelayForTesting = nil }
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repository")
    let currentProbe = GitHubCurrentQueryProbe()
    await currentProbe.setResult(try Self.pullRequest(repositoryID: fork))
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [], checkProbe: GitHubCheckReadProbe(),
      currentProbe: currentProbe)
    _ = await fixture.open()
    try await fixture.waitForAcceptedList()
    await fixture.leaveClosedTabs()
    let runtime = fixture.runtime
    guard case .created = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected a second tab")
    }
    await runtime.reconcileGitFocusedRepoRuntime()
    let second = try resolvedContext(in: runtime)
    XCTAssertEqual(second.repositoryID, fixture.localRepositoryID)
    let secondTargetID = fixture.coordinator.captureLocalContext(
      Self.gitContext(
        localRepositoryID: second.repositoryID, tabID: second.workspaceTabID,
        generation: second.contextGeneration))
    let ready = await fixture.coordinator.waitUntilTargetReady(secondTargetID)
    XCTAssertTrue(ready)
    await fixture.resolveProbe.moving(to: fork)

    fixture.coordinator.gitConfigChanged(in: fixture.localRepositoryID)

    for tabID in [fixture.context.workspaceTabID, second.workspaceTabID] {
      let model = try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.model(for: tabID))
      let showsFork = await waitUntilGitContext {
        GitPanelPullRequestModel(
          projection: nativeGitHubPullRequestsProjection(model), isAttached: true
        ).rows.map(\.id.repositoryID) == [fork]
      }
      XCTAssertTrue(showsFork, tabID.rawValue)
    }
    let visible = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: second.workspaceTabID))
    let knowsCurrentPullRequest = await waitUntilGitContext {
      visible.gitHubProjection.currentPullRequestTargetID != nil
    }
    XCTAssertTrue(knowsCurrentPullRequest)
  }

  func testShowingTheListKeepsACurrentBranchThatArrivesMeanwhile() async throws {
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [], checkProbe: GitHubCheckReadProbe())
    let coordinator = fixture.coordinator
    let target = try XCTUnwrap(coordinator.targets[fixture.targetID])
    let upstream = try XCTUnwrap(target.publishedUpstream)
    let query = try XCTUnwrap(
      coordinator.currentQuery(
        for: target, repositoryID: fixture.repositoryID,
        head: GitHubHeadRefIdentity(
          repositoryID: fixture.repositoryID, fullRef: upstream.headFullRef,
          objectID: upstream.remoteTrackingObjectID)))

    let answered = GitHubWorkflowCoordinator.Target(
      id: target.id, localRepositoryID: target.localRepositoryID,
      contextGeneration: target.contextGeneration, workspaceTabID: target.workspaceTabID,
      binding: target.binding, currentQuery: query, pullRequest: nil,
      localFullRef: target.localFullRef, localHeadObjectID: target.localHeadObjectID,
      workingTreeDirty: target.workingTreeDirty, publishedUpstream: upstream, slice: target.slice)

    // Which of the two comes first varies, so one try can miss the overlap.
    for _ in 1...50 {
      coordinator.targets[fixture.targetID] = target
      let showing = Task { await coordinator.reproject(targetID: fixture.targetID) }
      await Task.yield()
      coordinator.targets[fixture.targetID] = answered
      await showing.value
      XCTAssertEqual(coordinator.targets[fixture.targetID]?.currentQuery, query)
    }
  }

  func testSavedRowsOfTheNewRepositoryShowWithoutGitHub() async throws {
    GitHubWorkflowCoordinator.configSettleDelayForTesting = .milliseconds(5)
    defer { GitHubWorkflowCoordinator.configSettleDelayForTesting = nil }
    let saved = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true,
      cached: GitHubCachedProjection(
        value: [try Self.pullRequest(repositoryID: saved)], freshness: .stale),
      freshList: [], listError: .unreachable, checkProbe: GitHubCheckReadProbe())
    let fork = try GitHubRepositoryID(host: "github.com", nameWithOwner: "fork/repository")
    await fixture.resolveProbe.moving(to: fork)
    _ = await fixture.open()
    try await fixture.waitForRows(of: fork)

    await fixture.resolveProbe.moving(to: saved)
    fixture.coordinator.gitConfigChanged(in: fixture.localRepositoryID)

    try await fixture.waitForRows(of: saved)
  }

  func testAPushFromATerminalMovesTheRowWithoutReadingTheListAgain() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let pushed = try Self.pullRequest(
      repositoryID: repositoryID, headObjectID: GitObjectID(String(repeating: "c", count: 40)))
    let currentProbe = GitHubCurrentQueryProbe()
    let checkProbe = GitHubCheckReadProbe()
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      checkProbe: checkProbe, currentProbe: currentProbe)
    _ = await fixture.open()
    try await fixture.waitForCheckReads(1)

    await currentProbe.setResult(pushed)
    await checkProbe.returning(head: pushed.headObjectID)
    _ = await fixture.coordinator.refreshCapturedCurrentPullRequest(targetID: fixture.targetID)
    try await fixture.waitForCheckReads(2)

    let rows = await fixture.store.model(for: fixture.localRepositoryID)?.lists[.initial]?.value
    XCTAssertEqual(rows, [pushed])
    let listReads = await fixture.listProbe.readCount()
    XCTAssertEqual(listReads, 1)
  }

  func testPollReadsAListThatWasNeverRead() async throws {
    let fixture = try await makeLoadOnOpenFixture(savedBinding: true, cached: nil, freshList: [])

    _ = await fixture.open(onlyUnsettled: true)
    try await fixture.waitForAcceptedList()

    let listReads = await fixture.listProbe.readCount()
    XCTAssertEqual(listReads, 1)
  }

  func testReopeningAListWithSettledChecksReadsNoChecks() async throws {
    let repositoryID = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repository")
    let checkProbe = GitHubCheckReadProbe()
    let fixture = try await makeLoadOnOpenFixture(
      savedBinding: true, cached: nil, freshList: [try Self.pullRequest(repositoryID: repositoryID)],
      checkProbe: checkProbe)

    _ = await fixture.open()
    try await fixture.waitForCheckReads(1)
    fixture.rewindLastLook()
    _ = await fixture.open(onlyUnsettled: true)
    for _ in 0..<50 { await Task.yield() }

    let reads = await checkProbe.snapshot().count
    XCTAssertEqual(reads, 1)
  }

  private func makeLoadOnOpenFixture(
    savedBinding: Bool, cached: GitHubCachedProjection<[GitHubPullRequestSummary]>?,
    freshList: [GitHubPullRequestSummary], suspendsList: Bool = false,
    resolveError: GitHubServiceError? = nil, listError: GitHubServiceError? = nil,
    headError: GitHubServiceError? = nil,
    checkProbe: GitHubCheckReadProbe? = nil, currentProbe: GitHubCurrentQueryProbe? = nil,
    forwardedMethods: Set<String>? = nil
  ) async throws -> LoadOnOpenFixture {
    let directory = try runtimeTemporaryDirectory()
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let listProbe = GitHubListQueryProbe(result: freshList, suspends: suspendsList)
    await listProbe.failing(listError)
    let persistence = GitHubPersistenceAdapter(
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, query in query.repositoryID == repositoryID ? cached : nil },
      saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
      loadBinding: { _ in savedBinding ? repositoryID : nil }, saveBinding: { _, _ in })
    let metadataProbe = GitHubNetworkReadProbe()
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { binding in
          await metadataProbe.record()
          if let error = await metadataProbe.error { throw error }
          return try GitHubRepositoryMetadata(
            repositoryID: binding.repositoryID,
            url: URL(string: "https://github.com/owner/repository")!, defaultBranch: "main")
        },
        current: { query in
          guard let currentProbe else { throw GitHubRuntimeTestError.unexpectedRead }
          return await currentProbe.read(query)
        },
        list: { query in
          let rows = await listProbe.read(query)
          guard query.repositoryID == repositoryID else {
            return [try await Self.pullRequest(repositoryID: query.repositoryID)]
          }
          if let error = await listProbe.error { throw error }
          return rows
        },
        checks: GitHubCheckReadProbe.reader(checkProbe)),
      persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved, saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let resolveProbe = GitHubNetworkReadProbe()
    await resolveProbe.failing(resolveError)
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in
        await resolveProbe.record()
        if let error = await resolveProbe.error { throw error }
        let current = await resolveProbe.movedTo ?? repositoryID
        return try GitHubResolvedRepository(
          id: current, url: URL(string: "https://github.com/\(current.nameWithOwner)")!,
          defaultBranch: "main", allowedMergeMethods: [.mergeCommit],
          defaultMergeMethod: .mergeCommit)
      },
      resolvePublishedHead: { _, upstream in
        if let headError { throw headError }
        return try GitHubHeadRefIdentity(
          repositoryID: repositoryID, fullRef: upstream.headFullRef,
          objectID: upstream.remoteTrackingObjectID)
      },
      forwardedMethods: forwardedMethods,
      executorReference: try boundGitHubExecutorReference(),
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let restored = await coordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let captured = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration)
    let targetID = coordinator.captureLocalContext(captured)
    let ready = await coordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(ready)
    return LoadOnOpenFixture(
      runtime: runtime, coordinator: coordinator, store: store, listProbe: listProbe,
      metadataProbe: metadataProbe, targetID: targetID,
      localRepositoryID: context.repositoryID, repositoryID: repositoryID,
      resolveProbe: resolveProbe, checkProbe: checkProbe, context: captured,
      focused: try XCTUnwrap(runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)))
  }
}

@MainActor
struct LoadOnOpenFixture {
  let runtime: IbudoRuntime
  let coordinator: GitHubWorkflowCoordinator
  let store: GitHubRepositoryStore
  let listProbe: GitHubListQueryProbe
  let metadataProbe: GitHubNetworkReadProbe
  let targetID: String
  let localRepositoryID: GitRepositoryID
  let repositoryID: GitHubRepositoryID
  let resolveProbe: GitHubNetworkReadProbe
  let checkProbe: GitHubCheckReadProbe?
  let context: GitFocusedRepoContext
  let focused: GitFocusedRepoRuntimeModel

  func panel() throws -> GitPanelPullRequestModel {
    GitPanelPullRequestModel(
      projection: nativeGitHubPullRequestsProjection(focused), isAttached: true)
  }

  /// The panel's load-on-open request: re-select the list that is already shown.
  func open(onlyUnsettled: Bool = false) async -> GitActionResult {
    await coordinator.selectPullRequestList(
      targetID: targetID, filter: GitHubPullRequestListSelection.initial.filter,
      showsCurrentBranch: false, onlyUnsettled: onlyUnsettled)
  }

  /// The coordinator keeps the targets of tabs that were closed.
  func leaveClosedTabs() async {
    for number in 1...9 {
      let id = coordinator.captureLocalContext(
        RuntimeLaunchBootstrapGitHubTests.gitContext(
          localRepositoryID: localRepositoryID,
          tabID: WorkspaceTabID(rawValue: "closed-\(number)"), generation: 99))
      _ = await coordinator.waitUntilTargetReady(id)
    }
  }

  func rewindLastLook() {
    coordinator.listLoadStarts[localRepositoryID]?[.initial] = .distantPast
  }

  func waitForCheckReads(
    _ count: Int, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while await checkProbe?.snapshot().count ?? 0 < count {
      guard ContinuousClock.now < deadline else {
        XCTFail("Timed out waiting for \(count) check reads", file: file, line: line)
        throw GitTestWaitTimeout(description: "Timed out waiting for check reads")
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  func waitForDefaultBranch(
    _ name: String, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while await store.model(for: localRepositoryID)?.metadata.value?.defaultBranch != name {
      guard ContinuousClock.now < deadline else {
        XCTFail("Timed out waiting for the default branch", file: file, line: line)
        throw GitTestWaitTimeout(description: "Timed out waiting for the default branch")
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  func waitForRows(
    of repositoryID: GitHubRepositoryID, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try await waitForList(file: file, line: line) {
      $0?.value?.map(\.id.repositoryID) == [repositoryID]
    }
  }

  func waitForAcceptedList(file: StaticString = #filePath, line: UInt = #line) async throws {
    try await waitForList(file: file, line: line) { $0?.refreshState == .accepted }
  }

  func waitForList(
    file: StaticString = #filePath, line: UInt = #line,
    _ condition: (GitHubProjection<[GitHubPullRequestSummary]>?) -> Bool
  ) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(10))
    while true {
      let list = await store.model(for: localRepositoryID)?.lists[.initial]
      if condition(list) { return }
      guard ContinuousClock.now < deadline else {
        XCTFail("Timed out waiting for pull request list state", file: file, line: line)
        throw GitTestWaitTimeout(description: "Timed out waiting for pull request list state")
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}
