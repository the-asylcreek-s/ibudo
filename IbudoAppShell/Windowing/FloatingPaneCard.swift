import IbudoCore
import IbudoPaneRuntime
import SwiftUI

/// The floating pane's title bar over its terminal. The main window leaves out its own content under
/// it, so its glass is this pane's too.
public struct FloatingPaneCard: View {
  static let cornerRadius: CGFloat = 12
  private static let shape = RoundedRectangle(cornerRadius: cornerRadius)

  private let pane: () -> PaneContentRecord?
  private let folder: (PaneContentRecord) -> String?
  private let terminal: (PaneContentRecord) -> AnyView
  private let dockAnchor: IbudoMenuAnchor
  private let dockItems: () -> [IbudoMenuItem]
  private let close: () -> Void

  public init(
    pane: @escaping () -> PaneContentRecord?, folder: @escaping (PaneContentRecord) -> String?,
    terminal: @escaping (PaneContentRecord) -> AnyView, dockAnchor: IbudoMenuAnchor,
    dockItems: @escaping () -> [IbudoMenuItem], close: @escaping () -> Void
  ) {
    self.pane = pane
    self.folder = folder
    self.terminal = terminal
    self.dockAnchor = dockAnchor
    self.dockItems = dockItems
    self.close = close
  }

  public var body: some View {
    if let pane = pane() {
      VStack(spacing: 0) {
        PaneWindowHeader(pane: pane, folder: folder(pane)) {
          IbudoMenuButton(anchor: dockAnchor, items: dockItems) {
            HStack(spacing: 3) {
              Text("Dock")
              Image(systemName: "chevron.down")
                .imageScale(.small)
            }
            .foregroundStyle(IbudoTheme.secondaryText)
            .padding(.horizontal, 5)
            .frame(height: 21)
          }
          .help("Dock")
          PaneWindowButton(title: "Close", systemImage: "xmark", action: close)
        }
        terminal(pane)
          .padding([.horizontal, .bottom], 7)
      }
      .background {
        PaneRegionFills()
          .clipShape(Self.shape)
      }
      .accessibilityElement(children: .contain)
      .accessibilityAddTraits(.isModal)
      .accessibilityLabel(pane.effectiveTitle)
    }
  }
}
