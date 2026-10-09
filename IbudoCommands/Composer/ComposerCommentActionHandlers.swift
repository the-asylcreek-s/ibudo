import Foundation
import IbudoCore

/// Palette requests retain identity, never a copied comment or a selected-tab fallback.
public struct ComposerCommentActionHandlers: Sendable {
  public let openAvailability: ActionAvailabilityEvaluator
  public let open: ActionHandler
  public let deleteAvailability: ActionAvailabilityEvaluator
  public let delete: ActionHandler

  public init(
    comment: @escaping @Sendable (WorkspaceTabID, ComposerSourceCommentID) -> ComposerSourceComment?,
    sourceAvailable: @escaping @Sendable (WorkspaceTabID, ComposerSourceComment) -> Bool,
    openSource: @escaping @Sendable (WorkspaceTabID, ComposerSourceCommentID) -> ComposerActionUpdateResult,
    deleteComment: @escaping @Sendable (WorkspaceTabID, ComposerSourceCommentID) -> ComposerActionUpdateResult
  ) {
    let availability: ActionAvailabilityEvaluator = { request, context in
      guard let target = Self.target(request, context: context),
        let value = comment(target.tab, target.comment)
      else { return .unavailable(Self.missingComment) }
      if request.id == "composer.comment.open", !sourceAvailable(target.tab, value) {
        return .unavailable(Self.missingSource)
      }
      return .available
    }
    openAvailability = availability
    deleteAvailability = availability
    let handler: ActionHandler = { request, context, _ in
      guard case .available = availability(request, context),
        let target = Self.target(request, context: context)
      else {
        if case .unavailable(let reason) = availability(request, context) { return .unavailable(reason) }
        return .unavailable(Self.missingComment)
      }
      let result = request.id == "composer.comment.open"
        ? openSource(target.tab, target.comment) : deleteComment(target.tab, target.comment)
      switch result {
      case .updated: return .succeeded(ActionDispatchReceipt(actionID: request.id))
      case .unavailable(let reason): return .unavailable(reason)
      case .failed(let failure): return .failed(failure)
      }
    }
    open = handler
    delete = handler
  }

  public static let unavailable = Self(
    comment: { _, _ in nil }, sourceAvailable: { _, _ in false },
    openSource: { _, _ in .unavailable(missingSource) },
    deleteComment: { _, _ in .unavailable(missingComment) })

  public static let missingComment = ActionUnavailable(
    reason: "Composer comment is no longer available.", diagnosticCode: "composer_comment_unavailable")
  public static let missingSource = ActionUnavailable(
    reason: "Comment source is no longer available.", diagnosticCode: "composer_comment_source_unavailable")

  private static func target(_ request: ActionRequest, context: ActionContextSnapshot)
    -> (tab: WorkspaceTabID, comment: ComposerSourceCommentID)?
  {
    guard case .string(let tab)? = request.payload["workspace_tab_id"],
      case .string(let comment)? = request.payload["comment_id"],
      !tab.isEmpty, !comment.isEmpty,
      context.workspaceTab?.id == WorkspaceTabID(tab)
    else { return nil }
    return (WorkspaceTabID(tab), ComposerSourceCommentID(comment))
  }
}
