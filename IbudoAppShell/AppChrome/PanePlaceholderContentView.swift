import Bonsplit
import SwiftUI

public struct PanePlaceholderContentView: View {
  let pane: PanePlaceholderItem
  let bonsplitPaneID: PaneID
  let splitRight: (PaneID) -> Void
  let splitDown: (PaneID) -> Void

  public init(
    pane: PanePlaceholderItem,
    bonsplitPaneID: PaneID,
    splitRight: @escaping (PaneID) -> Void,
    splitDown: @escaping (PaneID) -> Void
  ) {
    self.pane = pane
    self.bonsplitPaneID = bonsplitPaneID
    self.splitRight = splitRight
    self.splitDown = splitDown
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text("\(pane.displayIndex)")
          .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
          .foregroundStyle(IbudoTheme.accent)
          .frame(width: 22, height: 22)
          .background(AppChromeStyle.regionRaisedFill)

        Text(pane.title)
          .font(AppChromeStyle.labelFont(size: 12, weight: .medium))
          .foregroundStyle(AppChromeStyle.primaryText)

        Spacer(minLength: 0)
      }

      Text(pane.kind.rawValue)
        .font(AppChromeStyle.bodyFont(size: 12))
        .foregroundStyle(AppChromeStyle.secondaryText)

      HStack(spacing: 8) {
        Button("Split Right") { splitRight(bonsplitPaneID) }
        Button("Split Down") { splitDown(bonsplitPaneID) }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)

      Spacer(minLength: 0)
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(AppChromeStyle.regionSunkenFill)
  }
}
