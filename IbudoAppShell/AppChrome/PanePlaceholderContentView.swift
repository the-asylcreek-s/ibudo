import Bonsplit
import IbudoCore
import SwiftUI

public struct PanePlaceholderContentView: View {
  let pane: PanePlaceholderItem
  let splitRight: (PaneContentID) -> Void
  let splitDown: (PaneContentID) -> Void

  public init(
    pane: PanePlaceholderItem,
    splitRight: @escaping (PaneContentID) -> Void,
    splitDown: @escaping (PaneContentID) -> Void
  ) {
    self.pane = pane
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
        Button { splitRight(pane.id) } label: { Text("Split Right").font(AppChromeStyle.bodyFont(size: 11)) }
        Button { splitDown(pane.id) } label: { Text("Split Down").font(AppChromeStyle.bodyFont(size: 11)) }
      }
      .buttonStyle(.bordered)
      .controlSize(.small)

      Spacer(minLength: 0)
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color.clear)
  }
}
