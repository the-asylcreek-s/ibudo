import Bonsplit
import SwiftUI

public struct BonsplitPaneLayoutView: View {
  private let surface: BonsplitWorkspaceTabSurface

  public init(surface: BonsplitWorkspaceTabSurface) {
    self.surface = surface
  }

  public var body: some View {
    BonsplitView(controller: surface.controller) { tab, paneID in
      surface.renderContent(for: tab.id, in: paneID)
    } emptyPane: { _ in
      EmptyView()
    }
  }
}
