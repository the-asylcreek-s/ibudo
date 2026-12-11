import IbudoCore
import Testing

@Suite("GitRemoteSyncPolicySwiftPMTests")
struct GitRemoteSyncPolicySwiftPMTests {
  @Test
  func globalUnavailabilityRowsSuppressEveryAction() throws {
    let rows: [(GitRemoteSyncPolicyInput, GitRemoteSyncUnavailableReason)] = [
      (.noRepository, .noRepository),
      (.remoteContext, .remoteContext),
      (try input(isBusy: true), .busy),
      (try input(isAuthorityStale: true), .staleAuthority),
    ]

    for (input, reason) in rows {
      let availability = GitRemoteSyncPolicy.availability(for: input)
      #expect(availability.fetch == .unavailable(reason))
      #expect(availability.pull == .unavailable(reason))
      #expect(availability.push == .unavailable(reason))
      #expect(availability.publish == .unavailable(reason))
    }
  }

  @Test
  func detachedHeadStillAllowsExactFetch() throws {
    let availability = GitRemoteSyncPolicy.availability(
      for: try input(localFullRef: nil, remotes: ["backup"])
    )

    #expect(availability.fetch == .available(.fetch(try GitRemoteName("backup"))))
    #expect(availability.pull == .unavailable(.detachedHead))
    #expect(availability.push == .unavailable(.detachedHead))
    #expect(availability.publish == .unavailable(.detachedHead))
  }

  @Test
  func attachedUnbornBranchAllowsFetchButNotPublish() throws {
    let availability = GitRemoteSyncPolicy.availability(
      for: try input(localObjectID: nil, remotes: ["backup"])
    )

    #expect(availability.fetch == .available(.fetch(try GitRemoteName("backup"))))
    #expect(availability.pull == .unavailable(.noUpstream))
    #expect(availability.push == .unavailable(.noUpstream))
    #expect(availability.publish == .unavailable(.missingLocalObject))
  }

  @Test
  func noRemoteOneRemoteAndManyRemoteSelectionNeverPreferOrigin() throws {
    let none = GitRemoteSyncPolicy.availability(for: try input(remotes: []))
    #expect(none.fetch == .unavailable(.noRemotes))
    #expect(none.pull == .unavailable(.noUpstream))
    #expect(none.push == .unavailable(.noUpstream))
    #expect(none.publish == .unavailable(.noRemotes))

    let one = GitRemoteSyncPolicy.availability(for: try input(remotes: ["backup"]))
    #expect(one.fetch == .available(.fetch(try GitRemoteName("backup"))))
    #expect(one.publish == .available(.publish(try GitRemoteName("backup"))))

    let many = GitRemoteSyncPolicy.availability(
      for: try input(remotes: ["backup", "origin"])
    )
    let choices = try [GitRemoteName("backup"), GitRemoteName("origin")]
    #expect(many.fetch == .requiresRemoteSelection(.fetch, choices))
    #expect(many.publish == .requiresRemoteSelection(.publish, choices))
  }

  @Test
  func exactUpstreamSelectsFetchPullAndPush() throws {
    let upstream = try makeUpstream(remoteName: "upstream")
    let availability = GitRemoteSyncPolicy.availability(
      for: try input(remotes: ["origin", "upstream"], upstream: upstream)
    )

    #expect(availability.fetch == .available(.fetch(try GitRemoteName("upstream"))))
    #expect(availability.pull == .available(.pull))
    #expect(availability.push == .available(.push))
    #expect(availability.publish == .unavailable(.upstreamAlreadyConfigured))
  }

  @Test
  func upstreamMustStillNameAnExactConfiguredRemote() throws {
    let availability = GitRemoteSyncPolicy.availability(
      for: try input(remotes: ["backup"], upstream: makeUpstream(remoteName: "gone"))
    )

    #expect(availability.fetch == .unavailable(.staleAuthority))
    #expect(availability.pull == .unavailable(.staleAuthority))
    #expect(availability.push == .unavailable(.staleAuthority))
    #expect(availability.publish == .unavailable(.staleAuthority))
  }

  @Test
  func missingUpstreamTrackingRefBlocksPullAndPushButNotFetch() throws {
    let upstream = try makeUpstream(remoteName: "upstream", hasTrackingRef: false)
    let availability = GitRemoteSyncPolicy.availability(
      for: try input(remotes: ["upstream"], upstream: upstream)
    )

    #expect(availability.fetch == .available(.fetch(try GitRemoteName("upstream"))))
    #expect(availability.pull == .unavailable(.missingUpstreamTrackingRef))
    #expect(availability.push == .unavailable(.missingUpstreamTrackingRef))
  }

  @Test
  func optionLikeRemoteIsExactAuthorityExceptForPull() throws {
    for name in ["--all", "-evil"] {
      let remoteName = try GitRemoteName(name)
      let noUpstream = GitRemoteSyncPolicy.availability(for: try input(remotes: [name]))
      #expect(noUpstream.fetch == .available(.fetch(remoteName)))
      #expect(noUpstream.publish == .available(.publish(remoteName)))

      let withUpstream = GitRemoteSyncPolicy.availability(
        for: try input(remotes: [name], upstream: makeUpstream(remoteName: name))
      )
      #expect(withUpstream.fetch == .available(.fetch(remoteName)))
      #expect(withUpstream.pull == .unavailable(.optionLikePullRemote))
      #expect(withUpstream.push == .available(.push))
      #expect(
        GitRemoteSyncPolicy.supportsEndOfOptionsRemote(
          GitRemoteSyncAction.push, remoteName: remoteName))
      #expect(
        GitRemoteSyncPolicy.supportsEndOfOptionsRemote(
          GitRemoteSyncRemoteOperandUse.exactReadback, remoteName: remoteName))
    }
  }

  @Test
  func optionLikePickerSelectionRemainsExact() throws {
    let availability = GitRemoteSyncPolicy.availability(
      for: try input(remotes: ["origin", "-evil"])
    )
    let choices = try [GitRemoteName("origin"), GitRemoteName("-evil")]

    #expect(availability.fetch == .requiresRemoteSelection(.fetch, choices))
    #expect(availability.publish == .requiresRemoteSelection(.publish, choices))
  }

  @Test
  func unresolvedBlockSuppressesPushAndPublishUntilExactFetchIsAccepted() throws {
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let blockedRemote = try GitRemoteName("upstream")
    let block = GitRemoteSyncUnresolvedBlock(
      repositoryID: repositoryID,
      remoteName: blockedRemote,
      action: .push
    )
    let blockedPush = GitRemoteSyncPolicy.availability(
      for: try input(
        repositoryID: repositoryID,
        remotes: ["upstream"],
        upstream: makeUpstream(remoteName: "upstream"),
        unresolvedBlock: block
      )
    )
    #expect(blockedPush.push == .unavailable(.unresolvedOutcome))
    #expect(blockedPush.publish == .unavailable(.unresolvedOutcome))
    #expect(blockedPush.fetch == .available(.fetch(blockedRemote)))

    let blockedPublish = GitRemoteSyncPolicy.availability(
      for: try input(repositoryID: repositoryID, remotes: ["upstream"], unresolvedBlock: block)
    )
    #expect(blockedPublish.publish == .unavailable(.unresolvedOutcome))

    #expect(
      GitRemoteSyncPolicy.unresolvedBlock(
        afterAcceptedFetchOf: try GitRemoteName("other"),
        repositoryID: repositoryID,
        currentBlock: block
      ) == block
    )
    #expect(
      GitRemoteSyncPolicy.unresolvedBlock(
        afterAcceptedFetchOf: blockedRemote,
        repositoryID: repositoryID,
        currentBlock: block
      ) == nil
    )
    #expect(
      GitRemoteSyncPolicy.unresolvedBlock(
        afterAcceptedFetchOf: blockedRemote,
        repositoryID: GitRepositoryID(root: "/tmp/other"),
        currentBlock: block
      ) == block
    )
  }

  @Test
  func unresolvedRemoteTakesFetchRecoveryPrecedenceOverChangedUpstream() throws {
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let blockedRemote = try GitRemoteName("origin")
    let block = GitRemoteSyncUnresolvedBlock(
      repositoryID: repositoryID,
      remoteName: blockedRemote,
      action: .push
    )
    let availability = GitRemoteSyncPolicy.availability(
      for: try input(
        repositoryID: repositoryID,
        remotes: ["origin", "backup"],
        upstream: makeUpstream(remoteName: "backup"),
        unresolvedBlock: block
      )
    )

    #expect(availability.fetch == .available(.fetch(blockedRemote)))
    #expect(availability.pull == .available(.pull))
    #expect(availability.push == .unavailable(.unresolvedOutcome))
    #expect(availability.publish == .unavailable(.unresolvedOutcome))
  }

  @Test
  func removedUnresolvedRemoteFailsClosedWithStableRecoveryState() throws {
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let block = GitRemoteSyncUnresolvedBlock(
      repositoryID: repositoryID,
      remoteName: try GitRemoteName("origin"),
      action: .publish
    )
    let availability = GitRemoteSyncPolicy.availability(
      for: try input(
        repositoryID: repositoryID,
        remotes: ["backup"],
        upstream: makeUpstream(remoteName: "backup"),
        unresolvedBlock: block
      )
    )

    #expect(availability.fetch == .unavailable(.unresolvedRemoteNotConfigured))
    #expect(availability.pull == .available(.pull))
    #expect(availability.push == .unavailable(.unresolvedOutcome))
    #expect(availability.publish == .unavailable(.unresolvedOutcome))
  }

  @Test
  func cachedCountsNeverChangeAuthority() throws {
    let low = GitRemoteSyncPolicy.availability(
      for: try input(remotes: ["upstream"], upstream: makeUpstream(remoteName: "upstream"))
    )
    let high = GitRemoteSyncPolicy.availability(
      for: try input(
        remotes: ["upstream"], upstream: makeUpstream(remoteName: "upstream"),
        aheadCount: 999, behindCount: 999
      )
    )

    #expect(low == high)
  }

  @Test
  func postStartLocalRefreshMatrixIsActionSpecific() throws {
    let branchOnly = GitRemoteSyncLocalRefreshEffect(
      repositorySlices: [.branch],
      invalidatesActiveWorkingTreeDiffs: false
    )
    let pull = GitRemoteSyncLocalRefreshEffect(
      repositorySlices: [.branch, .workingTree, .history],
      invalidatesActiveWorkingTreeDiffs: true
    )

    #expect(
      GitRemoteSyncPolicy.localRefreshEffect(afterStarting: .fetch(try GitRemoteName("r")))
        == branchOnly)
    #expect(GitRemoteSyncPolicy.localRefreshEffect(afterStarting: .pull) == pull)
    #expect(GitRemoteSyncPolicy.localRefreshEffect(afterStarting: .push) == branchOnly)
    #expect(
      GitRemoteSyncPolicy.localRefreshEffect(afterStarting: .publish(try GitRemoteName("r")))
        == branchOnly)
  }

  @Test
  func githubRefreshMatrixIsSuccessOnly() throws {
    let actions: [GitRemoteSyncAction] = [
      .fetch(try GitRemoteName("r")), .pull, .push, .publish(try GitRemoteName("r")),
    ]
    for action in actions {
      #expect(
        GitRemoteSyncPolicy.gitHubRefreshEffect(
          for: action, outcome: .notApplied(.rejected), localHeadChanged: true) == .none
      )
    }

    #expect(
      GitRemoteSyncPolicy.gitHubRefreshEffect(
        for: .fetch(try GitRemoteName("r")), outcome: .succeeded) == .currentBranchPullRequest
    )
    #expect(
      GitRemoteSyncPolicy.gitHubRefreshEffect(
        for: .pull, outcome: .succeeded, localHeadChanged: false) == .none
    )
    #expect(
      GitRemoteSyncPolicy.gitHubRefreshEffect(
        for: .pull, outcome: .succeeded, localHeadChanged: true) == .currentBranchAndLists
    )
    #expect(
      GitRemoteSyncPolicy.gitHubRefreshEffect(for: .push, outcome: .succeeded)
        == .currentBranchAndLists
    )
    #expect(
      GitRemoteSyncPolicy.gitHubRefreshEffect(
        for: .publish(try GitRemoteName("r")), outcome: .succeeded)
        == .currentBranchAndLists
    )
  }

  @Test
  func variantsOfASingleRemoteOfferPruneOnly() throws {
    let variants = GitRemoteSyncPolicy.variants(for: try input(remotes: ["origin"]))

    #expect(variants.fetch == [.fetchPrune(nil)])
    #expect(!variants.fetchRequiresRemote)
    #expect(variants.pull.isEmpty)
    #expect(variants.publish.isEmpty)
  }

  @Test
  func variantsWithUpstreamAndSeveralRemotesAddFetchAllAndPullChoices() throws {
    let upstream = try makeUpstream(remoteName: "upstream")
    let variants = GitRemoteSyncPolicy.variants(
      for: try input(remotes: ["origin", "upstream"], upstream: upstream))

    #expect(variants.fetch == [.fetchPrune(nil), .fetchAll])
    #expect(
      variants.pull == [
        .pullMerge, .pullRebase,
        .fastForwardOnly(try GitFullRef("refs/heads/main"), upstream: "upstream/main"),
      ])
    #expect(!variants.publishRequiresRemote)
  }

  @Test
  func variantsListEveryRemoteWhenFetchAndPublishNeedAChoice() throws {
    let variants = GitRemoteSyncPolicy.variants(for: try input(remotes: ["backup", "origin"]))
    let backup = try GitRemoteName("backup")
    let origin = try GitRemoteName("origin")

    #expect(variants.fetchRequiresRemote)
    #expect(variants.publishRequiresRemote)
    #expect(
      variants.fetch == [
        .fetch(backup), .fetchPrune(backup), .fetch(origin), .fetchPrune(origin), .fetchAll,
      ])
    #expect(variants.publish == [.publish(backup), .publish(origin)])
  }

  @Test
  func variantsAreEmptyWhileBusyBlockedOrWithoutARepository() throws {
    for input in [
      GitRemoteSyncPolicyInput.noRepository, .remoteContext, try input(isBusy: true),
      try input(isAuthorityStale: true),
    ] {
      #expect(GitRemoteSyncPolicy.variants(for: input) == .none)
    }
  }

  @Test
  func variantsStayAvailableOnDetachedHeadForFetchOnly() throws {
    let variants = GitRemoteSyncPolicy.variants(
      for: try input(localFullRef: nil, remotes: ["backup", "origin"]))

    #expect(!variants.fetch.isEmpty)
    #expect(variants.pull.isEmpty)
    #expect(variants.publish.isEmpty)
  }

  @Test
  func unresolvedBlockPinsFetchVariantsToTheBlockedRemoteAndStopsDelete() throws {
    let block = GitRemoteSyncUnresolvedBlock(
      repositoryID: GitRepositoryID(root: "/tmp/project"),
      remoteName: try GitRemoteName("origin"), action: .deleteRemoteBranch)
    let blocked = try input(remotes: ["backup", "origin"], unresolvedBlock: block)

    let variants = GitRemoteSyncPolicy.variants(for: blocked)
    #expect(variants.fetch == [.fetchPrune(nil), .fetchAll])
    #expect(
      GitRemoteSyncPolicy.deleteRemoteBranchUnavailableReason(
        remote: try GitRemoteName("origin"), for: blocked) == .unresolvedOutcome)
    #expect(
      GitRemoteSyncPolicy.deleteRemoteBranchUnavailableReason(
        remote: try GitRemoteName("origin"), for: try input(remotes: ["origin"])) == nil)
    #expect(
      GitRemoteSyncPolicy.deleteRemoteBranchUnavailableReason(
        remote: try GitRemoteName("gone"), for: try input(remotes: ["origin"])) == .noRemotes)
  }

  @Test
  func pushVariantsOfferChoosingAndUnsettingTheUpstreamOnlyWhenPushCanRun() throws {
    let upstream = try makeUpstream(remoteName: "origin")
    let variants = GitRemoteSyncPolicy.variants(for: try input(remotes: ["origin"], upstream: upstream))

    #expect(variants.push == [.chooseUpstream, .unsetUpstream(try GitFullRef("refs/heads/main"))])
    #expect(GitRemoteSyncPolicy.variants(for: try input(remotes: ["origin"])).push.isEmpty)
    #expect(
      GitRemoteSyncPolicy.variants(
        for: try input(remotes: ["origin"], upstream: upstream, isBusy: true)
      ).push.isEmpty)
  }

  private func input(
    repositoryID: GitRepositoryID = GitRepositoryID(root: "/tmp/project"),
    localFullRef: String? = "refs/heads/main",
    localObjectID: GitObjectID? = try? GitObjectID(String(repeating: "a", count: 40)),
    remotes: [String] = ["origin"],
    upstream: GitRemoteSyncUpstream? = nil,
    isBusy: Bool = false,
    isAuthorityStale: Bool = false,
    unresolvedBlock: GitRemoteSyncUnresolvedBlock? = nil,
    aheadCount: Int = 0,
    behindCount: Int = 0
  ) throws -> GitRemoteSyncPolicyInput {
    GitRemoteSyncPolicyInput.localRepository(
      GitRemoteSyncCachedAuthority(
        repositoryID: repositoryID,
        contextGeneration: 1,
        localFullRef: try localFullRef.map(GitFullRef.init),
        localObjectID: localObjectID,
        configuredRemoteNames: try remotes.map { try GitRemoteName($0) },
        upstream: upstream,
        aheadCount: aheadCount,
        behindCount: behindCount
      ),
      isBusy: isBusy,
      isAuthorityStale: isAuthorityStale,
      unresolvedBlock: unresolvedBlock
    )
  }

  private func makeUpstream(
    remoteName: String,
    hasTrackingRef: Bool = true
  ) throws -> GitRemoteSyncUpstream {
    GitRemoteSyncUpstream(
      remoteName: try GitRemoteName(remoteName),
      remoteFullRef: try GitFullRef("refs/heads/main"),
      remoteTrackingFullRef: hasTrackingRef
        ? try GitFullRef("refs/remotes/\(remoteName)/main") : nil,
      remoteTrackingObjectID: hasTrackingRef ? try objectID("b") : nil
    )
  }

  private func objectID(_ character: Character) throws -> GitObjectID {
    try GitObjectID(String(repeating: character, count: 40))
  }
}
