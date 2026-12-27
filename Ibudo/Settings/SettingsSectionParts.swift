import IbudoAppShell
import IbudoStorage
import SwiftUI

/// The settings form sets one font and colour for every row, which also replaces the native header
/// and footer styles. These set them again, so a header outranks its rows and a footer does not.
struct SettingsSectionHeader: View {
  let title: String
  /// Marks a section that lists problems.
  var warns = false

  init(_ title: String, warns: Bool = false) {
    self.title = title
    self.warns = warns
  }

  var body: some View {
    HStack(spacing: IbudoTheme.scaled(5)) {
      if warns { SettingsProblemIcon(color: IbudoTheme.warning) }
      // Set apart by weight, not size: section titles stay at the chosen interface size.
      Text(title).font(IbudoTheme.swiftUIFont(size: 13, weight: .bold))
        .foregroundStyle(IbudoTheme.foreground)
    }
    .padding(.top, IbudoTheme.scaledExtra(6))
  }
}

/// Text that explains a row or a section.
struct SettingsHelpText: View {
  let text: String
  var color: Color?

  init(_ text: String, color: Color? = nil) {
    self.text = text
    self.color = color
  }

  var body: some View {
    Text(text).font(IbudoTheme.swiftUIFont(size: 11))
      .foregroundStyle(color ?? IbudoTheme.secondaryText)
  }
}

struct SettingsProblemIcon: View {
  let color: Color

  var body: some View {
    Image(systemName: "exclamationmark.triangle.fill").font(IbudoTheme.iconFont(size: 11))
      .foregroundStyle(color).accessibilityHidden(true)
  }
}

/// Sits beside something the config files change from its default.
struct SettingsResetButton: View {
  let help: String
  let label: String
  let identifier: String
  let action: () -> Void
  @State private var isHovered = false

  init(help: String, label: String, identifier: String, action: @escaping () -> Void) {
    self.help = help
    self.label = label
    self.identifier = identifier
    self.action = action
  }

  init(setting: ConfigurationSetting, action: @escaping () -> Void) {
    self.init(
      help: "Reset to Default", label: "Reset \(setting.label) to Default",
      identifier: "\(setting.rawValue).reset", action: action)
  }

  var body: some View {
    Button(action: action) {
      Image(systemName: "arrow.uturn.backward")
        .font(IbudoTheme.iconFont(size: 10, weight: .medium))
        .foregroundStyle(isHovered ? IbudoTheme.foreground : IbudoTheme.secondaryText)
        .frame(width: IbudoTheme.scaled(16), height: IbudoTheme.scaled(16))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .help(help)
    .accessibilityLabel(label)
    .accessibilityIdentifier(identifier)
  }
}

/// Sample text in the font a group of rows edits, boxed so it does not read as another setting.
struct SettingsFontPreview: View {
  let sample: String
  let font: Font

  var body: some View {
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(5)) {
      Text("Preview").font(IbudoTheme.swiftUIFont(size: 10)).foregroundStyle(IbudoTheme.tertiaryText)
      Text(sample).font(font).lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, IbudoTheme.scaled(10)).padding(.vertical, IbudoTheme.scaled(8))
    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
    .overlay {
      RoundedRectangle(cornerRadius: 6).strokeBorder(IbudoTheme.foreground.opacity(0.15))
    }
    .padding(.vertical, IbudoTheme.scaled(4))
    .accessibilityElement(children: .combine)
  }
}
