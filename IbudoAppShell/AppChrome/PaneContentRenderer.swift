import IbudoCore
import SwiftUI

public struct PaneContentRenderRequest: Equatable, Sendable {
  public var paneContentID: PaneContentID
  public var displayIndex: Int
  public var title: String
  public var kind: PaneKind
  public var isFocused: Bool

  public init(
    paneContentID: PaneContentID,
    displayIndex: Int,
    title: String,
    kind: PaneKind,
    isFocused: Bool
  ) {
    self.paneContentID = paneContentID
    self.displayIndex = displayIndex
    self.title = title
    self.kind = kind
    self.isFocused = isFocused
  }
}

@MainActor
public struct PaneContentRenderer {
  public var render: (PaneContentRenderRequest) -> AnyView
  public var repairVisibleContent: ([PaneContentRenderRequest]) -> Void

  public init(
    render: @escaping (PaneContentRenderRequest) -> AnyView,
    repairVisibleContent: @escaping ([PaneContentRenderRequest]) -> Void = { _ in }
  ) {
    self.render = render
    self.repairVisibleContent = repairVisibleContent
  }

  public static func placeholder(
    splitRight: @escaping (PaneContentID) -> Void,
    splitDown: @escaping (PaneContentID) -> Void
  ) -> PaneContentRenderer {
    PaneContentRenderer { request in
      AnyView(
        PanePlaceholderContentView(
          pane: PanePlaceholderItem(
            id: request.paneContentID,
            displayIndex: request.displayIndex,
            title: request.title,
            kind: request.kind
          ),
          splitRight: splitRight,
          splitDown: splitDown
        )
      )
    }
  }
}
