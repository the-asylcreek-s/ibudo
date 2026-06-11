import Bonsplit
import SwiftUI

public struct BonsplitPaneLayoutView: View {
  private let surface: BonsplitWorkspaceTabSurface

  public init(surface: BonsplitWorkspaceTabSurface) {
    self.surface = surface
  }

  public var body: some View {
    BonsplitView(controller: surface.controller) { tab, paneID in
      if let pane = surface.placeholderItem(for: tab.id) {
        PanePlaceholderContentView(
          pane: pane,
          bonsplitPaneID: paneID,
          splitRight: surface.splitRight,
          splitDown: surface.splitDown
        )
      } else {
        EmptyView()
      }
    } emptyPane: { _ in
      EmptyView()
    }
  }
}
