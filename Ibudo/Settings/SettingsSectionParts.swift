import IbudoAppShell
import IbudoStorage
import SwiftUI

struct SettingsSectionHeader: View {
  let title: String
  /// Marks a section that lists problems.
  var warns = false
  var help: String?

  init(_ title: String, warns: Bool = false, help: String? = nil) {
    self.title = title
    self.warns = warns
    self.help = help
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: IbudoTheme.scaled(5)) {
        if warns { SettingsProblemIcon(color: IbudoTheme.warning) }
        Text(title).font(IbudoTheme.swiftUIFont(size: 13, weight: .semibold))
          .foregroundStyle(IbudoTheme.foreground.opacity(0.80)).accessibilityAddTraits(.isHeader)
      }
      if let help { SettingsHelpText(help) }
    }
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
        .foregroundStyle(isHovered ? IbudoTheme.foreground : IbudoTheme.tertiaryText)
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

/// Sample text in the font the rows under it edit.
struct SettingsFontPreview: View {
  let sample: String
  let font: Font

  var body: some View {
    Text(sample).font(font).lineLimit(1).foregroundStyle(IbudoTheme.foreground)
      .padding(.horizontal, IbudoTheme.scaled(12))
      .frame(maxWidth: .infinity, minHeight: IbudoTheme.scaled(48), alignment: .leading)
      .background(SettingsStyle.sampleFill, in: .rect(cornerRadius: 7))
      .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(SettingsStyle.line) }
      .padding(.vertical, IbudoTheme.scaled(4))
      .accessibilityLabel("Preview, \(sample)")
  }
}
