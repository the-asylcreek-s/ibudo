import Foundation
import IbudoCore

/// Configured remotes for the Remotes palette scope. Enter fetches from the remote; prune, publish and copy URL sit on ⌘K.
/// Availability comes from the remote-sync actions, so it follows `GitRemoteSyncPolicy`.
public struct GitRemoteRootSearchSource: Sendable {
  private let repositoryID: GitRepositoryID
  private let remotes: [GitRemoteName]
  private let upstreamRemote: GitRemoteName?
  private let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability

  public init(
    repositoryID: GitRepositoryID,
    remotes: [GitRemoteName],
    upstreamRemote: GitRemoteName?,
    availability:
      @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = {
        _, _ in .available
      }
  ) {
    self.repositoryID = repositoryID
    self.remotes = remotes
    self.upstreamRemote = upstreamRemote
    self.availability = availability
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    remotes.map { row(for: $0, context: context.capturedActionContext) }
  }

  private func row(for remote: GitRemoteName, context: ActionContextSnapshot) -> RootSearchRow {
    let payload: [String: ActionPayload] = ["remote": .string(remote.rawValue)]
    func action(_ title: String, _ id: ActionID) -> RootSearchAction {
      RootSearchAction(
        title: title, actionID: id, payload: payload,
        availability: availability(ActionRequest(id: id, payload: payload), context))
    }
    return RootSearchRow(
      id: "git-remote:\(repositoryID.root):\(remote.rawValue)", kind: .gitRemote,
      title: remote.rawValue,
      subtitle: remote == upstreamRemote ? "Upstream remote" : "Remote",
      category: ActionCategory.git.rawValue,
      typeLabel: RootSearchResultKind.gitRemote.typeLabel, actionID: nil, context: .gitPanel,
      primaryAction: action("Fetch", "git.fetch"),
      secondaryActions: [
        action("Fetch and Prune", "git.fetch_prune"),
        action("Publish Current Branch", "git.publish"),
        action("Copy URL", "git.copy_remote_url"),
      ],
      usageID: RootSearchRow.itemUsageID(
        "git-remote", RootSearchRow.usageScope(for: repositoryID.endpoint), repositoryID.root,
        remote.rawValue))
  }
}
