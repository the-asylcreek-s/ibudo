import Foundation
import IbudoCore
import Testing

@Suite("GitHistoryStashContractSwiftPMTests")
struct GitHistoryStashContractSwiftPMTests {
  @Test
  func rowsRetainFullObjectIdentityAndNativeOrder() throws {
    let first = try objectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let second = try objectID("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    let third = try objectID("cccccccccccccccccccccccccccccccccccccccc")
    let fourth = try objectID("dddddddddddddddddddddddddddddddddddddddd")
    let history = [
      GitHistoryEntry(
        objectID: first,
        authorName: "A",
        subject: "Newest"
      ),
      GitHistoryEntry(
        objectID: second,
        authorName: "B",
        subject: "Older"
      ),
    ]
    let stashes = [
      GitStashEntry(
        ref: "stash@{0}",
        index: 0,
        objectID: third,
        subject: "Newest stash"
      ),
      GitStashEntry(
        ref: "stash@{1}",
        index: 1,
        objectID: fourth,
        subject: "Older stash"
      ),
    ]

    #expect(history.map(\.objectID) == [first, second])
    #expect(stashes.map(\.objectID) == [third, fourth])
    #expect(stashes.map(\.ref) == ["stash@{0}", "stash@{1}"])
    #expect(stashes.map(\.index) == [0, 1])
  }

  @Test
  func capturedSourcesPersistDistinctKindsAndExactObjectIdentity() throws {
    let commitID = try objectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let stashID = try objectID("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    let sources: [CapturedDiffSource] = [
      .workingTree(.staged),
      .commit(objectID: commitID),
      .stash(
        ref: "stash@{3}",
        objectID: stashID
      ),
    ]

    for source in sources {
      let decoded = try JSONDecoder().decode(
        CapturedDiffSource.self,
        from: JSONEncoder().encode(source)
      )
      #expect(decoded == source)
    }
    #expect(
      CapturedDiffSource.stash(
        ref: "stash@{0}",
        objectID: stashID
      ).hasSameStableIdentity(
        as: .stash(
          ref: "stash@{8}",
          objectID: stashID
        )
      )
    )
    #expect(
      !CapturedDiffSource.commit(
        objectID: stashID
      ).hasSameStableIdentity(
        as: .stash(
          ref: "stash@{0}",
          objectID: stashID
        )
      )
    )
  }

  @Test
  func opaquePresentationIDsCarryNoRepositoryOrGitIdentity() throws {
    let historyID = GitHistoryPresentationID()
    let stashID = GitStashPresentationID()
    let sensitiveValues = [
      "/workspace/project",
      "stash@{0}",
      "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
    ]
    let historyPayload = try JSONEncoder().encode(historyID)
    let stashPayload = try JSONEncoder().encode(stashID)

    #expect(
      try JSONDecoder().decode(
        GitHistoryPresentationID.self,
        from: historyPayload
      ) == historyID
    )
    #expect(
      try JSONDecoder().decode(
        GitStashPresentationID.self,
        from: stashPayload
      ) == stashID
    )
    #expect(historyID.token.uuidString.count == 36)
    #expect(stashID.token.uuidString.count == 36)
    for sensitiveValue in sensitiveValues {
      #expect(!String(decoding: historyPayload, as: UTF8.self).contains(sensitiveValue))
      #expect(!String(decoding: stashPayload, as: UTF8.self).contains(sensitiveValue))
    }
  }

  @Test(arguments: [
    "",
    "abcdef123456",
    String(repeating: "g", count: 40),
    String(repeating: "a", count: 39),
    String(repeating: "a", count: 65),
  ])
  func malformedOrAbbreviatedObjectIDsAreRejected(value: String) {
    #expect(throws: GitObjectIDError.self) {
      try GitObjectID(value)
    }
  }

  @Test
  func fullShaOneAndSha256ObjectIDsAreAccepted() throws {
    #expect(try GitObjectID(String(repeating: "a", count: 40)).rawValue.count == 40)
    #expect(try GitObjectID(String(repeating: "b", count: 64)).rawValue.count == 64)
  }

  @Test(arguments: GitStashCreateTarget.allCases)
  func conflictedTreesMakeEveryCreateTargetUnavailable(target: GitStashCreateTarget) {
    let snapshot = GitWorkingTreeSnapshot(statusBuckets: [.conflicted])

    #expect(
      GitStashCreateTargetPolicy.availability(of: target, in: snapshot)
        == .unavailable(.conflicted)
    )
  }

  @Test
  func createTargetsUseOnlyTheirSupportedWorkingTreeRows() {
    let staged = GitWorkingTreeSnapshot(statusBuckets: [.staged])
    let unstaged = GitWorkingTreeSnapshot(statusBuckets: [.unstaged])
    let untracked = GitWorkingTreeSnapshot(statusBuckets: [.untracked])
    let ignored = GitWorkingTreeSnapshot(statusBuckets: [.ignored])

    #expect(GitStashCreateTarget.allCases == [
      .tracked, .trackedKeepingIndex, .includeUntracked, .staged, .validatedUnstaged,
    ])
    #expect(GitStashCreateTargetPolicy.availability(of: .tracked, in: staged) == .available)
    #expect(
      GitStashCreateTargetPolicy.availability(of: .trackedKeepingIndex, in: staged)
        == .available
    )
    #expect(
      GitStashCreateTargetPolicy.availability(of: .trackedKeepingIndex, in: unstaged)
        == .available
    )
    #expect(
      GitStashCreateTargetPolicy.availability(of: .includeUntracked, in: untracked)
        == .available
    )
    #expect(
      GitStashCreateTargetPolicy.availability(of: .staged, in: unstaged)
        == .unavailable(.noEligibleChanges)
    )
    #expect(
      GitStashCreateTargetPolicy.availability(of: .validatedUnstaged, in: unstaged)
        == .available
    )
    #expect(
      GitStashCreateTargetPolicy.availability(of: .includeUntracked, in: ignored)
        == .unavailable(.noEligibleChanges)
    )
  }

  @Test
  func renameAndDeleteLaneEligibilityUsesExplicitStagedState() {
    let stagedOnly = GitWorkingTreeSnapshot(
      statusBuckets: [.renamed, .deleted],
      changedFiles: [
        GitChangedFile(
          path: "Renamed.swift",
          status: .renamed,
          stagedState: .renamed,
          unstagedState: .none,
          bucket: .renamed
        ),
        GitChangedFile(
          path: "Deleted.swift",
          status: .deleted,
          stagedState: .deleted,
          unstagedState: .none,
          bucket: .deleted
        ),
      ]
    )

    #expect(stagedOnly.isDirtyForStashMutation)
    #expect(GitStashCreateTargetPolicy.availability(of: .staged, in: stagedOnly) == .available)
    #expect(
      GitStashCreateTargetPolicy.availability(of: .trackedKeepingIndex, in: stagedOnly)
        == .available
    )
    #expect(
      GitStashCreateTargetPolicy.availability(of: .validatedUnstaged, in: stagedOnly)
        == .unavailable(.noEligibleChanges)
    )
  }

  @Test
  func renameAndDeleteLaneEligibilityUsesExplicitUnstagedState() {
    let unstaged = GitWorkingTreeSnapshot(
      statusBuckets: [.renamed, .deleted],
      changedFiles: [
        GitChangedFile(
          path: "Renamed.swift",
          status: .renamed,
          stagedState: .none,
          unstagedState: .renamed,
          bucket: .renamed
        ),
        GitChangedFile(
          path: "Deleted.swift",
          status: .deleted,
          stagedState: .none,
          unstagedState: .deleted,
          bucket: .deleted
        ),
      ]
    )

    #expect(unstaged.isDirtyForStashMutation)
    #expect(
      GitStashCreateTargetPolicy.availability(of: .trackedKeepingIndex, in: unstaged)
        == .available
    )
    #expect(
      GitStashCreateTargetPolicy.availability(of: .validatedUnstaged, in: unstaged)
        == .available
    )
  }

  @Test(arguments: GitStashCreateTarget.allCases)
  func unsupportedTreesMakeEveryCreateTargetUnavailable(target: GitStashCreateTarget) {
    let snapshot = GitWorkingTreeSnapshot(statusBuckets: [.staged, .unstaged, .untracked])

    #expect(
      GitStashCreateTargetPolicy.availability(
        of: target,
        in: snapshot,
        supportState: .unsupported
      ) == .unavailable(.unsupported)
    )
  }

  @Test(arguments: [
    GitStatusBucket.staged,
    .unstaged,
    .untracked,
    .partiallyStaged,
    .renamed,
    .deleted,
    .conflicted,
  ])
  func everySpecifiedChangeBucketIsDirty(bucket: GitStatusBucket) {
    #expect(GitWorkingTreeSnapshot(statusBuckets: [bucket]).isDirtyForStashMutation)
  }

  @Test
  func ignoredOnlyTreeIsClean() {
    let ignored = GitChangedFile(
      path: "Derived/output",
      status: .ignored,
      unstagedState: .ignored,
      bucket: .ignored
    )

    #expect(
      !GitWorkingTreeSnapshot(statusBuckets: [.ignored], changedFiles: [ignored])
        .isDirtyForStashMutation
    )
  }

  @Test
  func confirmationRejectsMismatchAndReplay() throws {
    let firstObjectID = try objectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let secondObjectID = try objectID("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
    let binding = GitStashConfirmationBinding(
      repositoryID: GitRepositoryID(root: "/workspace/project"),
      action: .apply,
      stashObjectID: firstObjectID,
      stateGeneration: 9
    )
    let confirmationID = GitStashConfirmationID(rawValue: "confirmation-1")
    var authority = GitStashConfirmationAuthority()
    authority.issue(confirmationID, binding: binding)

    let mismatches = [
      GitStashConfirmationBinding(
        repositoryID: GitRepositoryID(root: "/workspace/other"),
        action: binding.action,
        stashObjectID: binding.stashObjectID,
        stateGeneration: binding.stateGeneration
      ),
      GitStashConfirmationBinding(
        repositoryID: binding.repositoryID,
        action: .pop,
        stashObjectID: binding.stashObjectID,
        stateGeneration: binding.stateGeneration
      ),
      GitStashConfirmationBinding(
        repositoryID: binding.repositoryID,
        action: binding.action,
        stashObjectID: secondObjectID,
        stateGeneration: binding.stateGeneration
      ),
      GitStashConfirmationBinding(
        repositoryID: binding.repositoryID,
        action: binding.action,
        stashObjectID: binding.stashObjectID,
        stateGeneration: 10
      ),
    ]
    for (index, mismatch) in mismatches.enumerated() {
      let id = GitStashConfirmationID(rawValue: "mismatch-\(index)")
      authority.issue(id, binding: binding)
      #expect(authority.consume(id, matching: mismatch) == .mismatched)
      #expect(authority.consume(id, matching: binding) == .replayed)
    }

    authority.issue(confirmationID, binding: binding)
    #expect(authority.consume(confirmationID, matching: binding) == .authorized)
    #expect(authority.consume(confirmationID, matching: binding) == .replayed)

    let secondID = GitStashConfirmationID(rawValue: "confirmation-2")
    authority.issue(secondID, binding: binding)
    #expect(authority.consume(secondID, matching: binding) == .authorized)
    #expect(authority.consume(secondID, matching: binding) == .replayed)
  }

  @Test
  func revokedConfirmationsLeaveNoTombstonesAndRemainUnauthorized() throws {
    let binding = GitStashConfirmationBinding(
      repositoryID: GitRepositoryID(root: "/workspace/project"),
      action: .apply,
      stashObjectID: try objectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
      stateGeneration: 9
    )
    var authority = GitStashConfirmationAuthority()
    let confirmationIDs = (0..<128).map {
      GitStashConfirmationID(rawValue: "cancelled-\($0)")
    }

    for confirmationID in confirmationIDs {
      let issued = authority.issue(confirmationID, binding: binding)
      let revoked = authority.revoke(confirmationID)
      #expect(issued)
      #expect(revoked)
    }

    #expect(authority.issuedCount == 0)
    #expect(authority.consumedCount == 0)
    for confirmationID in confirmationIDs {
      #expect(authority.consume(confirmationID, matching: binding) == .missing)
    }
    #expect(authority.consumedCount == 0)
  }

  @Test
  func capturedPaneReceiptUsesExactSourceIdentityAndAcceptedSlices() throws {
    let repositoryID = GitRepositoryID(root: "/workspace/project")
    let objectID = try objectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    let commit = GitChangesPaneRefreshReceipt(
      paneContentID: "pane-1",
      capturedRepositoryID: repositoryID,
      paneAcquisitionGeneration: 4,
      capturedSource: .commit(
        objectID: objectID
      )
    )
    let stash = GitChangesPaneRefreshReceipt(
      paneContentID: "pane-1",
      capturedRepositoryID: repositoryID,
      paneAcquisitionGeneration: 4,
      capturedSource: .stash(
        ref: "stash@{7}",
        objectID: objectID
      )
    )

    #expect(
      commit.capturedSourceIdentity
        == .commit(objectID: objectID)
    )
    #expect(commit.acceptedSlices == [.history])
    #expect(
      stash.capturedSourceIdentity
        == .stash(objectID: objectID)
    )
    #expect(stash.acceptedSlices == [.stash])
    #expect(commit != stash)
  }

  private func objectID(_ rawValue: String) throws -> GitObjectID {
    try GitObjectID(rawValue)
  }
}
