import Foundation
import IbudoCore

public struct GitStashSearchTarget: Sendable, Equatable {
  public let id: String
  public let entry: GitStashEntry

  public init(id: String, entry: GitStashEntry) {
    self.id = id
    self.entry = entry
  }
}

/// Stash rows for the Stash palette scope. Enter opens the diff; apply, pop and drop sit on ⌘K.
public struct GitStashRootSearchSource: Sendable {
  private let repositoryID: GitRepositoryID
  private let targets: [GitStashSearchTarget]
  private let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability

  public init(
    repositoryID: GitRepositoryID,
    targets: [GitStashSearchTarget],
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

  private func row(for target: GitStashSearchTarget, context: ActionContextSnapshot)
    -> RootSearchRow
  {
    let entry = target.entry
    let payload: [String: ActionPayload] = ["target_id": .string(target.id)]
    func action(_ title: String, _ id: ActionID) -> RootSearchAction {
      RootSearchAction(
        title: title, actionID: id, payload: payload,
        enabled: availability(ActionRequest(id: id, payload: payload), context) == .available)
    }
    return RootSearchRow(
      id: "git-stash:\(repositoryID.root):\(entry.ref)", kind: .gitStash,
      title: entry.subject.isEmpty ? entry.ref : entry.subject,
      subtitle: [entry.ref, entry.branchName.map { "on \($0)" }].compactMap { $0 }
        .joined(separator: " · "),
      category: ActionCategory.git.rawValue,
      typeLabel: RootSearchResultKind.gitStash.typeLabel, actionID: nil, context: .gitPanel,
      primaryAction: action("Open Diff", "git.open_stash_diff"),
      secondaryActions: [
        action("Apply", "git.apply_stash"),
        action("Pop", "git.pop_stash"),
        action("Drop", "git.drop_stash"),
      ],
      searchableText: [entry.ref, entry.subject, entry.branchName].compactMap { $0 }
        .joined(separator: " "),
      usageID: RootSearchRow.itemUsageID(
        "git-stash", RootSearchRow.usageScope(for: repositoryID.endpoint), repositoryID.root,
        entry.ref))
  }
}
