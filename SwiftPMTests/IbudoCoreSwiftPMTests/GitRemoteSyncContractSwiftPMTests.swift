import IbudoCore
import Testing

@Suite("GitRemoteSyncContractSwiftPMTests")
struct GitRemoteSyncContractSwiftPMTests {
  @Test
  func remoteNamesAreNonEmptyAndPreservedExactly() throws {
    #expect(throws: GitRemoteSyncContractError.emptyRemoteName) {
      try GitRemoteName("")
    }

    let option = try GitRemoteName("--all")
    let evil = try GitRemoteName("-evil")

    #expect(option.rawValue == "--all")
    #expect(evil.rawValue == "-evil")
    #expect(GitRemoteSyncAction.fetch(option).remoteName == option)
    #expect(GitRemoteSyncAction.publish(evil).remoteName == evil)
  }

  @Test
  func fullRefsRejectDisplayNames() {
    #expect(throws: GitRemoteSyncContractError.invalidFullRef) {
      try GitFullRef("main")
    }
  }

  @Test
  func authorityRetainsExactExecutionIdentity() throws {
    let localObject = try objectID("a")
    let trackingObject = try objectID("b")
    let remoteObject = try objectID("c")
    let upstream = GitRemoteSyncUpstream(
      remoteName: try GitRemoteName("-evil"),
      remoteFullRef: try GitFullRef("refs/heads/release/custom"),
      remoteTrackingFullRef: try GitFullRef("refs/remotes/-evil/mapped"),
      remoteTrackingObjectID: trackingObject
    )
    let authority = GitRemoteSyncAuthority(
      repositoryID: GitRepositoryID(root: "/tmp/../tmp/project"),
      contextGeneration: 7,
      localFullRef: try GitFullRef("refs/heads/local-name"),
      localObjectID: localObject,
      configuredRemoteNames: [try GitRemoteName("origin"), try GitRemoteName("-evil")],
      upstream: upstream,
      preCommandRemoteObservation: .object(remoteObject)
    )

    #expect(authority.repositoryID == GitRepositoryID(root: "/tmp/project"))
    #expect(authority.contextGeneration == 7)
    #expect(authority.localFullRef?.rawValue == "refs/heads/local-name")
    #expect(authority.localObjectID == localObject)
    #expect(authority.configuredRemoteNames.map(\.rawValue) == ["origin", "-evil"])
    #expect(authority.upstream == upstream)
    #expect(authority.preCommandRemoteObservation == .object(remoteObject))
  }

  @Test
  func commandDispositionAndOutcomesCoverEveryStableState() {
    let dispositions: Set<GitRemoteSyncCommandStartDisposition> = [.notStarted, .started]
    let outcomes: Set<GitRemoteSyncOutcome> = [
      .succeeded,
      .notApplied(.rejected),
      .authenticationRequired,
      .needsUserAction,
      .cancelled,
      .timedOut,
      .stale,
      .unresolved,
    ]

    #expect(dispositions.count == 2)
    #expect(outcomes.count == 8)
  }

  @Test
  func authorityRepresentsDetachedHeadAndAbsentPreCommandRemote() throws {
    let authority = GitRemoteSyncAuthority(
      repositoryID: GitRepositoryID(root: "/tmp/project"),
      contextGeneration: 1,
      localFullRef: nil,
      localObjectID: try objectID("d"),
      configuredRemoteNames: [try GitRemoteName("backup")],
      upstream: nil,
      preCommandRemoteObservation: .absent
    )

    #expect(authority.localFullRef == nil)
    #expect(authority.preCommandRemoteObservation == .absent)
  }

  @Test
  func authorityRepresentsAttachedUnbornBranchWithoutObject() throws {
    let authority = GitRemoteSyncAuthority(
      repositoryID: GitRepositoryID(root: "/tmp/project"),
      contextGeneration: 1,
      localFullRef: try GitFullRef("refs/heads/main"),
      localObjectID: nil,
      configuredRemoteNames: [try GitRemoteName("backup")],
      upstream: nil,
      preCommandRemoteObservation: nil
    )

    #expect(authority.localFullRef?.rawValue == "refs/heads/main")
    #expect(authority.localObjectID == nil)
  }

  @Test
  func projectionCarriesPickerPendingOutcomeAndExactUnresolvedBlock() throws {
    let repositoryID = GitRepositoryID(root: "/tmp/project")
    let blockedRemote = try GitRemoteName("upstream")
    let pendingAction = GitRemoteSyncAction.publish(try GitRemoteName("release"))
    let projection = GitRemoteSyncProjection(
      repositoryID: repositoryID,
      selectedPickerAction: .publish,
      pending: GitRemoteSyncPendingOperation(
        operationID: GitOperationID("publish-1"),
        action: pendingAction
      ),
      lastInlineOutcome: .unresolved,
      unresolvedBlock: GitRemoteSyncUnresolvedBlock(
        repositoryID: repositoryID,
        remoteName: blockedRemote,
        action: .push
      )
    )

    #expect(projection.selectedPickerAction == .publish)
    #expect(projection.pending?.action == pendingAction)
    #expect(projection.lastInlineOutcome == .unresolved)
    #expect(projection.unresolvedBlock?.remoteName == blockedRemote)
  }

  private func objectID(_ character: Character) throws -> GitObjectID {
    try GitObjectID(String(repeating: character, count: 40))
  }
}
