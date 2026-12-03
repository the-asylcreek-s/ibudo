import Foundation
import IbudoCore

public struct GitHistorySearchTarget: Sendable, Equatable {
  public let id: String
  public let entry: GitHistoryEntry

  public init(id: String, entry: GitHistoryEntry) {
    self.id = id
    self.entry = entry
  }
}

/// Commit rows for the Git history palette scope. Enter opens the commit diff.
public struct GitHistoryRootSearchSource: Sendable {
  private let repositoryID: GitRepositoryID
  private let targets: [GitHistorySearchTarget]
  private let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability

  public init(
    repositoryID: GitRepositoryID,
    targets: [GitHistorySearchTarget],
    availability:
      @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = {
        _, _ in .available
      }
  ) {
    self.repositoryID = repositoryID
    self.targets = targets
    self.availability = availability
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    targets.map { row(for: $0, context: context.capturedActionContext) }
  }

  private func row(for target: GitHistorySearchTarget, context: ActionContextSnapshot)
    -> RootSearchRow
  {
    let entry = target.entry
    let id: ActionID = "git.open_commit_diff"
    let payload: [String: ActionPayload] = ["target_id": .string(target.id)]
    let shortHash = entry.shortHash ?? String(entry.hash.prefix(7))
    return RootSearchRow(
      id: "git-commit:\(repositoryID.root):\(entry.hash)", kind: .gitCommit,
      title: entry.subject, subtitle: [shortHash, entry.authorName].joined(separator: " · "),
      category: ActionCategory.git.rawValue,
      typeLabel: RootSearchResultKind.gitCommit.typeLabel, actionID: nil, context: .gitPanel,
      primaryAction: RootSearchAction(
        title: "Open Commit Diff", actionID: id, payload: payload,
        enabled: availability(ActionRequest(id: id, payload: payload), context) == .available),
      secondaryActions: [],
      searchableText: [entry.hash, shortHash, entry.authorName, entry.body]
        .compactMap { $0 }.joined(separator: " "),
      usageID: RootSearchRow.itemUsageID(
        "git-commit", RootSearchRow.usageScope(for: repositoryID.endpoint), repositoryID.root,
        entry.hash))
  }
}
