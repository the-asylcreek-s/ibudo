import SwiftUI

struct IconActionButton: View {
  let systemName: String
  let tooltip: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      IconActionImage(systemName: systemName)
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
    .help(tooltip)
    .accessibilityLabel(tooltip)
  }
}

struct IconToggleButton: View {
  let systemName: String
  let tooltip: String
  @Binding var isOn: Bool

  var body: some View {
    Toggle(isOn: $isOn) {
      IconActionImage(systemName: systemName)
    }
    .toggleStyle(.button)
    .buttonStyle(.bordered)
    .controlSize(.small)
    .help(tooltip)
    .accessibilityLabel(tooltip)
  }
}

private struct IconActionImage: View {
  let systemName: String

  var body: some View {
    Image(systemName: systemName)
      .font(IbudoTheme.iconFont(size: 12, weight: .medium))
      .frame(width: IbudoTheme.scaled(14), height: IbudoTheme.scaled(14))
  }
}
