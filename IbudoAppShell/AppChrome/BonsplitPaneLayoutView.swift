import Bonsplit
import SwiftUI

public struct BonsplitPaneLayoutView: View {
  private let surface: BonsplitWorkspaceTabSurface

  public init(surface: BonsplitWorkspaceTabSurface) {
    self.surface = surface
  }

  public var body: some View {
    BonsplitView(controller: surface.controller) { tab, _ in
      if let pane = surface.placeholderItem(for: tab.id) {
        PanePlaceholderContentView(
          pane: pane,
          splitRight: { _ = surface.requestSplitRightFromVisibleControl(paneContentID: $0) },
          splitDown: { _ = surface.requestSplitDownFromVisibleControl(paneContentID: $0) }
        )
      } else {
        EmptyView()
      }
    } emptyPane: { _ in
      EmptyView()
    }
  }
}
