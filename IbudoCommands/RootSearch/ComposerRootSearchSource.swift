import IbudoCore

public struct ComposerRootSearchSource: Sendable {
  public init() {}

  public func rows(
    tabID: WorkspaceTabID, comments: [ComposerSourceComment], context: RootSearchContext,
    sourceAvailable: (ComposerSourceComment) -> Bool
  ) -> [RootSearchRow] {
    guard context.capturedActionContext.workspaceTab?.id == tabID else { return [] }
    return comments.map { comment in
      let available = sourceAvailable(comment)
      let payload: [String: ActionPayload] = [
        "workspace_tab_id": .string(tabID.rawValue), "comment_id": .string(comment.id.rawValue),
      ]
      return RootSearchRow(
        id: "composer-comment:\(tabID.rawValue):\(comment.id.rawValue)", kind: .comment,
        title: comment.commentText, subtitle: "\(comment.displayPath), \(comment.lineRange.label)",
        category: "Composer", typeLabel: RootSearchResultKind.comment.typeLabel, actionID: nil,
        context: .workspaceTab,
        primaryAction: RootSearchAction(
          title: "Open Source", actionID: "composer.comment.open", payload: payload,
          enabled: available,
          unavailableReason: available ? nil : "Comment source is no longer available."),
        secondaryActions: [RootSearchAction(
          title: "Delete Comment", actionID: "composer.comment.delete", payload: payload, enabled: true)],
        searchableText: "\(comment.location.path) \(comment.lineRange.label)")
    }
  }
}
