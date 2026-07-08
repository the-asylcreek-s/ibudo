import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI

public struct PaneContentRenderRequest: Equatable, Sendable {
  public var paneContentID: PaneContentID
  public var displayIndex: Int
  public var title: String
  public var kind: PaneKind
  public var paneContent: PaneContentRecord
  public var isKeyboardFocused: Bool

  public init(
    paneContentID: PaneContentID,
    displayIndex: Int,
    title: String,
    kind: PaneKind,
    paneContent: PaneContentRecord,
    isKeyboardFocused: Bool
  ) {
    self.paneContentID = paneContentID
    self.displayIndex = displayIndex
    self.title = title
    self.kind = kind
    self.paneContent = paneContent
    self.isKeyboardFocused = isKeyboardFocused
  }
}

@MainActor
public struct PaneContentRenderer {
  public var render: (PaneContentRenderRequest) -> AnyView
  public var renderFilePreview: (PaneContentRenderRequest) -> AnyView
  public var renderBrowser: (PaneContentRenderRequest) -> AnyView
  public var repairVisibleContent: ([PaneContentRenderRequest]) -> Void

  public init(
    render: @escaping (PaneContentRenderRequest) -> AnyView,
    renderFilePreview: @escaping (PaneContentRenderRequest) -> AnyView,
    renderBrowser: @escaping (PaneContentRenderRequest) -> AnyView,
    repairVisibleContent: @escaping ([PaneContentRenderRequest]) -> Void = { _ in }
  ) {
    self.render = render
    self.renderFilePreview = renderFilePreview
    self.renderBrowser = renderBrowser
    self.repairVisibleContent = repairVisibleContent
  }

  public init(
    render: @escaping (PaneContentRenderRequest) -> AnyView,
    renderFilePreview: @escaping (PaneContentRenderRequest) -> AnyView,
    repairVisibleContent: @escaping ([PaneContentRenderRequest]) -> Void = { _ in }
  ) {
    self.init(
      render: render,
      renderFilePreview: renderFilePreview,
      renderBrowser: Self.placeholderRenderer(splitRight: { _ in }, splitDown: { _ in }),
      repairVisibleContent: repairVisibleContent
    )
  }

  public init(
    render: @escaping (PaneContentRenderRequest) -> AnyView,
    repairVisibleContent: @escaping ([PaneContentRenderRequest]) -> Void = { _ in }
  ) {
    self.init(
      render: render,
      renderFilePreview: { request in
        AnyView(
          FilePreviewPaneView(
            request: request,
            state: .idle,
            dispatch: { _ in
              .unavailable(
                ActionUnavailable(
                  reason: "File preview state is not available.",
                  diagnosticCode: "file_preview_state_unavailable"
                ))
            }
          )
        )
      },
      renderBrowser: { request in
        AnyView(
          PanePlaceholderContentView(
            pane: PanePlaceholderItem(
              id: request.paneContentID,
              displayIndex: request.displayIndex,
              title: request.title,
              kind: request.kind
            ),
            splitRight: { _ in },
            splitDown: { _ in }
          )
        )
      },
      repairVisibleContent: repairVisibleContent
    )
  }

  public static func placeholder(
    splitRight: @escaping (PaneContentID) -> Void,
    splitDown: @escaping (PaneContentID) -> Void
  ) -> PaneContentRenderer {
    let renderPlaceholder = placeholderRenderer(splitRight: splitRight, splitDown: splitDown)
    return PaneContentRenderer(
      render: renderPlaceholder,
      renderFilePreview: renderPlaceholder,
      renderBrowser: renderPlaceholder
    )
  }

  private static func placeholderRenderer(
    splitRight: @escaping (PaneContentID) -> Void,
    splitDown: @escaping (PaneContentID) -> Void
  ) -> (PaneContentRenderRequest) -> AnyView {
    { request in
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
