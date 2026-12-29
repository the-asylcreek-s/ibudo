import IbudoPaneRuntime
import SwiftUI

/// A pane's place in its tab, which offers the pane back while it is in the popup.
public struct PanePopupSlot<Content: View>: View {
  private let isInPopup: () -> Bool
  private let putBack: () -> Void
  private let content: () -> Content

  public init(
    isInPopup: @escaping () -> Bool, putBack: @escaping () -> Void,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.isInPopup = isInPopup
    self.putBack = putBack
    self.content = content
  }

  public var body: some View {
    if isInPopup() {
      LocalServerPaneStatusView(
        message: "Open in a popup", actionTitle: "Put back", action: putBack)
    } else {
      content()
    }
  }
}

/// The popup window's header over the pane's terminal.
public struct PanePopupContent: View {
  private let pane: () -> PaneContentRecord?
  private let folder: (PaneContentRecord) -> String?
  private let terminal: (PaneContentRecord) -> AnyView
  private let putBack: () -> Void
  private let putBackAndGo: () -> Void

  public init(
    pane: @escaping () -> PaneContentRecord?, folder: @escaping (PaneContentRecord) -> String?,
    terminal: @escaping (PaneContentRecord) -> AnyView, putBack: @escaping () -> Void,
    putBackAndGo: @escaping () -> Void
  ) {
    self.pane = pane
    self.folder = folder
    self.terminal = terminal
    self.putBack = putBack
    self.putBackAndGo = putBackAndGo
  }

  public var body: some View {
    if let pane = pane() {
      VStack(spacing: 0) {
        header(pane)
        terminal(pane)
          .padding([.horizontal, .bottom], 7)
      }
      .background(IbudoTheme.background)
      .ignoresSafeArea()
    }
  }

  private func header(_ pane: PaneContentRecord) -> some View {
    let title = pane.effectiveTitle
    let folder = folder(pane)
    return HStack(spacing: 7) {
      Image(systemName: pane.kind.symbolName)
      Text(title)
        .lineLimit(1)
      if let host = BonsplitWorkspaceTabSurface.tabBadge(for: pane) {
        Text(host)
          .foregroundStyle(IbudoTheme.accent)
          .lineLimit(1)
      }
      Text(folder == title ? "" : folder ?? "")
        .foregroundStyle(IbudoTheme.secondaryText)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      button("Put back and go to it", systemImage: "arrow.up.forward.square", action: putBackAndGo)
      button("Put back", systemImage: "xmark", action: putBack)
    }
    .font(IbudoTheme.swiftUIFont(size: 11))
    .foregroundStyle(IbudoTheme.primaryText)
    .padding(.leading, 11)
    .padding(.trailing, 6)
    .frame(height: 27)
    .contentShape(Rectangle())
    .gesture(WindowDragGesture())
    .allowsWindowActivationEvents(true)
  }

  private func button(
    _ title: String, systemImage: String, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .foregroundStyle(IbudoTheme.secondaryText)
        .frame(width: 21, height: 21)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(title)
    .accessibilityLabel(title)
  }
}
