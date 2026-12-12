import SwiftUI

/// Borderless icon button for pane and drawer headers. Put neighbours in an `HStack(spacing: 2)`
/// with `iconButtonGroup()` so they read as one control, as in the diff toolbar.
struct IconActionButton: View {
  let systemName: String
  let tooltip: String
  var isActive = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: systemName)
        .font(IbudoTheme.iconFont(size: 12))
        .foregroundStyle(isActive ? IbudoTheme.accent : AppChromeStyle.secondaryText)
        .frame(width: IbudoTheme.scaled(26), height: IbudoTheme.scaled(26))
        .background(
          isActive ? IbudoTheme.accent.opacity(0.12) : Color.clear,
          in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(GitPanelButtonStyle())
    .help(tooltip)
    .accessibilityLabel(tooltip)
  }
}

struct IconToggleButton: View {
  let systemName: String
  let tooltip: String
  @Binding var isOn: Bool

  var body: some View {
    IconActionButton(systemName: systemName, tooltip: tooltip, isActive: isOn) { isOn.toggle() }
      .accessibilityAddTraits(isOn ? .isSelected : [])
      .accessibilityValue(isOn ? "On" : "Off")
  }
}

extension View {
  func iconButtonGroup() -> some View {
    padding(3)
      .background(
        AppChromeStyle.selectedTabFill,
        in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
  }
}
