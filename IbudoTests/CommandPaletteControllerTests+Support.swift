import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoAppShell

extension CommandPaletteControllerTests {
  static func row() -> RootSearchRow {
    RootSearchRowFixture.action()
  }

  static func row(actionID: ActionID) -> RootSearchRow {
    RootSearchRowFixture.action(actionID: actionID)
  }

  static func snippetLikeRow() -> RootSearchRow {
    let payload: [String: ActionPayload] = ["snippet_id": .string("snippet-1")]
    return RootSearchRow(
      id: "snippet:snippet-1",
      kind: .snippet,
      title: "Deploy Notes",
      subtitle: "pnpm deploy",
      category: "Snippets",
      typeLabel: RootSearchResultKind.snippet.typeLabel,
      actionID: nil,
      context: .workspace,
      shortcutLabel: nil,
      primaryAction: RootSearchAction(
        title: "Paste",
        actionID: "snippet.paste",
        payload: payload,
        enabled: true
      ),
      secondaryActions: [
        RootSearchAction(
          title: "Copy",
          actionID: "snippet.copy",
          payload: payload,
          enabled: true
        ),
        RootSearchAction(
          title: "Delete",
          actionID: "snippet.delete",
          payload: payload,
          enabled: false
        ),
        RootSearchAction(
          title: "Actions",
          actionID: nil,
          payload: payload,
          enabled: true
        ),
        RootSearchAction(
          title: "Edit",
          actionID: "snippet.edit",
          payload: payload,
          enabled: true
        ),
      ]
    )
  }

}
