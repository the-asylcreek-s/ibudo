import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI

extension EnvironmentValues {
  /// False while the pane is an unselected tab in its slot. Bonsplit keeps those views
  /// alive at zero opacity, which still holds their layer backing stores; AppKit hosts
  /// hide themselves so the stores can be released.
  @Entry public var paneContentIsVisible = true
}

public struct PaneContentRenderRequest: Equatable, Sendable {
  public var workspaceTabID: WorkspaceTabID
  public var paneContentID: PaneContentID
  public var displayIndex: Int
  public var title: String
  public var kind: PaneKind
  public var paneContent: PaneContentRecord
  public var isVisible: Bool
  public var isKeyboardFocused: Bool
  public var keyboardFocusRevision: UInt64

  public init(
    workspaceTabID: WorkspaceTabID = "",
    paneContentID: PaneContentID,
    displayIndex: Int,
    title: String,
    kind: PaneKind,
    paneContent: PaneContentRecord,
    isVisible: Bool = true,
    isKeyboardFocused: Bool,
    keyboardFocusRevision: UInt64 = 0
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.displayIndex = displayIndex
    self.title = title
    self.kind = kind
    self.paneContent = paneContent
    self.isVisible = isVisible
    self.isKeyboardFocused = isKeyboardFocused
    self.keyboardFocusRevision = keyboardFocusRevision
  }
}

@MainActor
public struct PaneContentRenderer {
  public var render: (PaneContentRenderRequest) -> AnyView
  public var renderFilePreview: (PaneContentRenderRequest) -> AnyView
  public var renderBrowser: (PaneContentRenderRequest) -> AnyView
  public var renderChanges: (PaneContentRenderRequest) -> AnyView
  public var repairVisibleContent: ([PaneContentRenderRequest]) -> Void

  public init(
    render: @escaping (PaneContentRenderRequest) -> AnyView,
    renderFilePreview: @escaping (PaneContentRenderRequest) -> AnyView,
    renderBrowser: @escaping (PaneContentRenderRequest) -> AnyView,
    renderChanges: @escaping (PaneContentRenderRequest) -> AnyView,
    repairVisibleContent: @escaping ([PaneContentRenderRequest]) -> Void = { _ in }
  ) {
    self.render = render
    self.renderFilePreview = renderFilePreview
    self.renderBrowser = renderBrowser
    self.renderChanges = renderChanges
    self.repairVisibleContent = repairVisibleContent
  }

  public init(
    render: @escaping (PaneContentRenderRequest) -> AnyView,
    renderFilePreview: @escaping (PaneContentRenderRequest) -> AnyView,
    renderBrowser: @escaping (PaneContentRenderRequest) -> AnyView,
    repairVisibleContent: @escaping ([PaneContentRenderRequest]) -> Void = { _ in }
  ) {
    self.init(
      render: render,
      renderFilePreview: renderFilePreview,
      renderBrowser: renderBrowser,
      renderChanges: Self.placeholderRenderer(splitRight: { _ in }, splitDown: { _ in }),
      repairVisibleContent: repairVisibleContent
    )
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
      renderChanges: Self.placeholderRenderer(splitRight: { _ in }, splitDown: { _ in }),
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
      renderChanges: { request in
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
      renderBrowser: renderPlaceholder,
      renderChanges: renderPlaceholder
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
