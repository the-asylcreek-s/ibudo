import IbudoCommands
import IbudoCore
import SwiftUI

/// Floating glass pills over the bottom of the list: feedback on the left when there is any,
/// the selected row's primary action and the actions affordance on the right.
struct CommandPalettePills: View {
  let model: CommandPaletteRenderModel

  var body: some View {
    HStack(alignment: .bottom, spacing: 12) {
      leadingPill
      Spacer(minLength: 0)
      trailingPill.layoutPriority(1)
    }
    .padding(.horizontal, CommandPaletteListLayout.pillBottomInset)
    .padding(.bottom, CommandPaletteListLayout.pillBottomInset)
    .chromeAnimation(
      value: [model.feedback != nil, model.showsPrimaryAction, model.showsActionsAffordance])
      .allowsHitTesting(false)
  }

  @ViewBuilder
  private var leadingPill: some View {
    if let feedback = model.feedback {
      pill { pillText(feedback) }.transition(.opacity)
    }
  }

  @ViewBuilder
  private var trailingPill: some View {
    if model.showsTrailingPill {
      pill {
        if model.showsPrimaryAction {
          pillText(model.bottomPrimaryActionTitle)
          CommandPaletteKeyCap(text: "↵")
        }
        if model.showsActionsAffordance {
          if model.showsPrimaryAction { pillDivider }
          pillText(model.actionsAffordanceLabel)
          CommandPaletteShortcutKeys(display: ShortcutDisplay(strokes: [model.actionsShortcutKeys]))
        }
      }
      .transition(.opacity)
    }
  }

  private func pill<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    HStack(spacing: 8, content: content)
      .padding(.horizontal, IbudoTheme.scaled(12))
      .frame(height: CommandPaletteListLayout.pillHeight)
      .glassEffect(.regular, in: Capsule())
  }

  private func pillText(_ text: String) -> some View {
    Text(text)
      .font(AppChromeStyle.labelFont(size: 12, weight: .regular))
      .foregroundStyle(AppChromeStyle.primaryText)
      .lineLimit(1)
      .truncationMode(.tail)
  }

  private var pillDivider: some View {
    Rectangle().fill(AppChromeStyle.separator).frame(width: 1, height: 12)
  }
}
