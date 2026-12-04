import Foundation
import IbudoCore

public struct SnippetRootSearchSource: Sendable {
  private let snippets: [Snippet]

  private let editRefusal: ActionUnavailable?
  private let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability

  /// `availability` decides Paste, which needs a terminal-like target pane or a focused composer.
  public init(
    snippets: [Snippet], editRefusal: ActionUnavailable? = nil,
    availability:
      @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = {
        _, _ in .available
      }
  ) {
    self.snippets = snippets
    self.editRefusal = editRefusal
    self.availability = availability
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    let rowContext: ActionContext =
      context.capturedActionContext.activePanelMode == .snippets ? .snippetsPanel : .workspace

    return snippets.map { snippet in
      let payload: [String: ActionPayload] = ["snippet_id": .string(snippet.id.rawValue)]
      return RootSearchRow(
        id: "snippet:\(snippet.id.rawValue)",
        kind: .snippet,
        title: snippet.title,
        subtitle: Self.preview(snippet.body),
        category: ActionCategory.snippets.rawValue,
        typeLabel: RootSearchResultKind.snippet.typeLabel,
        actionID: nil,
        context: rowContext,
        primaryAction: RootSearchAction(
          title: "Paste",
          actionID: "snippet.paste",
          payload: payload,
          availability: availability(
            ActionRequest(id: "snippet.paste", payload: payload), context.capturedActionContext)
        ),
        secondaryActions: [
          RootSearchAction(
            title: "Copy",
            actionID: "snippet.copy",
            payload: payload,
            enabled: true
          ),
          RootSearchAction(
            title: "Edit",
            actionID: "snippet.edit",
            payload: payload,
            refusal: editRefusal
          ),
        ],
        searchableText: "\(snippet.title) \(snippet.body)"
      )
    }
  }

  private static func preview(_ body: String) -> String {
    let singleLine =
      body
      .replacingOccurrences(of: "\r\n", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)

    guard singleLine.count > 80 else {
      return singleLine
    }

    return String(singleLine.prefix(77)) + "..."
  }
}
