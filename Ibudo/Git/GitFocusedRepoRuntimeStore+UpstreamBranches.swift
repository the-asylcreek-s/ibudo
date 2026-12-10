import IbudoCommands
import IbudoCore

extension GitFocusedRepoRuntimeStore {
  /// Availability for the local upstream actions, judged from the last branch snapshot.
  /// The mutation service revalidates against live Git before running anything.
  static func upstreamActionUnavailability(
    _ request: ActionRequest,
    snapshot: GitRepositorySnapshot,
    currentFullRef: String?
  ) -> ActionUnavailable? {
    guard case .string(let fullRefName) = request.payload["full_ref_name"],
      let branch = snapshot.branches.first(where: {
        $0.kind == .local && $0.fullRefName == fullRefName
      })
    else {
      return GitBranchActionHandlers.missingTarget()
    }
    switch request.id.rawValue {
    case GitBranchActionID.fastForwardBranch.rawValue:
      guard branch.upstreamFullRefName != nil, let track = branch.upstreamTrack else {
        return GitBranchActionHandlers.noUpstream()
      }
      switch track {
      case .behind:
        break
      case .gone:
        return GitBranchActionHandlers.upstreamGone()
      case .diverged:
        return GitBranchActionHandlers.fastForwardDiverged()
      case .upToDate, .ahead:
        return GitBranchActionHandlers.nothingToFastForward()
      }
      if currentFullRef != fullRefName, branch.checkedOutWorktreePath != nil {
        return GitBranchActionHandlers.otherWorktree()
      }
      return nil
    case GitBranchActionID.setUpstream.rawValue:
      guard case .string(let upstream) = request.payload["upstream_full_ref_name"],
        snapshot.branches.contains(where: {
          $0.kind == .remoteTracking && $0.fullRefName == upstream
        })
      else {
        return GitBranchActionHandlers.missingTarget()
      }
      return nil
    default:
      return branch.upstreamFullRefName == nil ? GitBranchActionHandlers.noUpstream() : nil
    }
  }

  /// Availability for Delete on Remote, judged from the last branch snapshot.
  /// The remote-sync service re-reads the remote's default branch and the ref's oid before it pushes.
  static func remoteBranchDeleteUnavailability(
    _ request: ActionRequest,
    snapshot: GitRepositorySnapshot
  ) -> ActionUnavailable? {
    guard case .string(let fullRefName) = request.payload["full_ref_name"],
      case .string(let rawObjectID) = request.payload["object_id"],
      let objectID = try? GitObjectID(rawObjectID),
      let branch = snapshot.branches.first(where: {
        $0.kind == .remoteTracking && $0.fullRefName == fullRefName && $0.objectID == objectID
      })
    else {
      return GitBranchActionHandlers.missingTarget()
    }
    return branch.isRemoteDefault ? GitBranchActionHandlers.remoteDefaultBranch() : nil
  }
}
