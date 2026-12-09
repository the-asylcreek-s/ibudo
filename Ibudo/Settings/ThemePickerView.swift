import IbudoAppShell
import IbudoCore
import IbudoStorage
import SwiftUI

extension ThemePickerServices {
  @MainActor static func production(_ configuration: AppConfigurationOwner) -> Self {
    let coordinator = AppThemeCoordinator.shared
    let client = OpenVSXThemeClient()
    return Self(
      list: { await coordinator.listThemes() },
      activeID: { coordinator.activeThemeID },
      save: { configuration.saveTheme($0, expected: try configuration.source()) },
      search: { try await client.search($0) },
      install: { try await coordinator.installOpenVSX($0, client: client) })
  }
}

/// One Form row: tabs and search above a fixed-height list. The list is lazy because Ghostty
/// ships about 900 themes, which a grouped Form would not defer.
struct ThemePickerView: View {
  @Bindable var model: ThemePickerModel
  let configuration: AppConfigurationOwner

  var body: some View {
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(8)) {
      HStack(spacing: IbudoTheme.scaled(8)) {
        IbudoSegmentedControl(
          selection: model.tab,
          segments: [(.installed, "Installed"), (.ghostty, "Ghostty"), (.openVSX, "Open VSX")],
          fontSize: 12, accessibilityLabel: "Theme source",
          accessibilityIdentifier: "settings.theme.source"
        ) { model.tab = $0 }
        .frame(width: IbudoTheme.scaled(250))
        // A grouped Form shows a TextField's title as a row label and right-aligns its text.
        TextField("Search themes", text: $model.query, prompt: Text("Search themes"))
          .labelsHidden().multilineTextAlignment(.leading).textFieldStyle(.roundedBorder)
      }
      if let error = model.error {
        Text(error).font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(IbudoTheme.error)
      }
      if model.tab == .openVSX {
        ThemePickerOpenVSXList(model: model)
      } else {
        list
      }
    }
    .padding(.vertical, IbudoTheme.scaledExtra(4))
    .task { await model.load() }
    // Saving resolves the theme a moment later, so the check mark follows the resolution itself;
    // a pick can resolve to the theme already applied.
    .onChange(of: AppThemeCoordinator.shared.activeThemeID) { model.refreshActive() }
  }

  @ViewBuilder private var list: some View {
    let rows = model.rows
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(rows) { row in
          ThemeRowView(row: row, isActive: model.isActive(row)) { model.choose(row) }
        }
        if rows.isEmpty {
          Text(model.isLoaded ? "No themes match." : "Loading themes…")
            .font(IbudoTheme.swiftUIFont(size: 12)).foregroundStyle(IbudoTheme.secondaryText)
            .padding(IbudoTheme.scaled(12))
        }
      }
    }
    .frame(height: IbudoTheme.scaled(300))
  }
}

private struct ThemeRowView: View {
  let row: ThemePickerModel.Row
  let isActive: Bool
  let choose: () -> Void

  var body: some View {
    Button(action: choose) {
      HStack(spacing: IbudoTheme.scaled(8)) {
        // Hidden rather than removed, so titles line up.
        Image(systemName: "checkmark").foregroundStyle(IbudoTheme.accent)
          .opacity(isActive ? 1 : 0)
        VStack(alignment: .leading, spacing: IbudoTheme.scaled(2)) {
          Text(row.title).font(IbudoTheme.swiftUIFont(size: 13)).lineLimit(1)
          if let subtitle = row.subtitle {
            Text(subtitle).font(IbudoTheme.swiftUIFont(size: 11))
              .foregroundStyle(IbudoTheme.secondaryText).lineLimit(1)
          }
        }
        Spacer(minLength: IbudoTheme.scaled(8))
        ThemeSwatchStrip(colors: row.swatch)
        Text(row.appearance?.rawValue ?? "").font(IbudoTheme.swiftUIFont(size: 11))
          .foregroundStyle(IbudoTheme.secondaryText).frame(width: IbudoTheme.scaled(34), alignment: .leading)
      }
      .padding(.horizontal, IbudoTheme.scaled(8)).padding(.vertical, IbudoTheme.scaled(5))
      .background(isActive ? IbudoTheme.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isActive ? .isSelected : [])
  }
}

/// Background, foreground and ANSI 0-7 as equal blocks in a fixed width.
private struct ThemeSwatchStrip: View {
  let colors: [ThemeColor]

  var body: some View {
    HStack(spacing: 0) {
      ForEach(Array(colors.enumerated()), id: \.offset) { _, color in Rectangle().fill(Color(color)) }
    }
    .frame(width: IbudoTheme.scaled(120), height: IbudoTheme.scaled(12))
    .overlay {
      if !colors.isEmpty { Rectangle().stroke(IbudoTheme.foreground.opacity(0.2), lineWidth: 0.5) }
    }
  }
}
