import IbudoAppShell
import IbudoCore
import SwiftUI

/// The Open VSX tab: themes grouped under one header per extension. Before anything is typed these
/// are the installed ones; then they are search results, where a tap installs and picks the theme.
struct ThemePickerOpenVSXList: View {
  let model: ThemePickerModel
  /// Runs on a click, ahead of picking the theme.
  let clicked: () -> Void
  /// The last results, kept on screen (dimmed) while the next search runs.
  @State private var previousResults: [OpenVSXExtension] = []

  var body: some View {
    LazyVStack(alignment: .leading, spacing: IbudoTheme.scaled(4)) {
      switch model.searchState {
      case .idle: installed
      case .searching where previousResults.isEmpty: note("Searching…")
      case .searching: results(previousResults, isStale: true)
      case .failed(let message): note(message, color: IbudoTheme.error)
      case .results(let found):
        if found.extensions.isEmpty, found.failedCount == 0 { note("No themes found.") }
        results(found.extensions, isStale: false)
        if found.failedCount > 0 {
          note(
            found.failedCount == 1
              ? "1 matching extension could not be loaded."
              : "\(found.failedCount) matching extensions could not be loaded.")
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .themeListScroll()
    .onChange(of: model.searchState) { _, state in
      switch state {
      case .results(let found): previousResults = found.extensions
      case .idle, .failed: previousResults = []
      case .searching: break
      }
    }
  }

  @ViewBuilder private var installed: some View {
    let groups = model.installedExtensions
    if groups.isEmpty { note("Type to search Open VSX themes") }
    ForEach(groups) { group in
      header("You have themes from \(group.id)")
      ForEach(group.rows) { row in ThemeRowView(model: model, row: row, clicked: clicked) }
    }
  }

  @ViewBuilder private func results(_ found: [OpenVSXExtension], isStale: Bool) -> some View {
    let extensions = model.filtered(found)
    if extensions.isEmpty, !found.isEmpty { note("No themes match.") }
    ForEach(extensions) { item in
      Group {
        header(item.headerText)
        ForEach(item.variants) { variant in
          VariantRow(
            variant: variant, swatch: model.swatch(of: variant), isActive: model.isActive(variant),
            isFetching: model.fetching.contains(variant.id),
            error: model.variantErrors[variant.id]
          ) {
            clicked()
            Task { await model.choose(variant) }
          }
        }
      }
      .chromeOpacity(isStale ? 0.5 : 1)
    }
  }

  private func header(_ text: String) -> some View {
    Text(text).font(IbudoTheme.swiftUIFont(size: 11))
      .foregroundStyle(IbudoTheme.secondaryText).lineLimit(1)
      .padding(.horizontal, IbudoTheme.scaled(8))
      .padding(.top, IbudoTheme.scaled(6))
  }

  private func note(_ text: String, color: Color = IbudoTheme.secondaryText) -> some View {
    Text(text).font(IbudoTheme.swiftUIFont(size: 12)).foregroundStyle(color)
      .padding(IbudoTheme.scaled(12))
  }
}

private struct VariantRow: View {
  let variant: OpenVSXVariant
  /// The installed copy's colours; nil while it is not installed.
  let swatch: [ThemeColor]?
  let isActive: Bool
  let isFetching: Bool
  let error: String?
  let choose: () -> Void

  var body: some View {
    let paint = ThemePaint(swatch)
    Button(action: choose) {
      HStack(spacing: IbudoTheme.scaled(8)) {
        if isActive { Image(systemName: "checkmark") }
        VStack(alignment: .leading, spacing: IbudoTheme.scaled(2)) {
          Text(variant.label).lineLimit(1)
          if let error {
            Text(error).font(IbudoTheme.swiftUIFont(size: 11))
              .foregroundStyle(IbudoTheme.error).lineLimit(1)
          }
        }
        Spacer(minLength: IbudoTheme.scaled(8))
        if isFetching {
          Text("fetching…").font(IbudoTheme.swiftUIFont(size: 11)).opacity(0.6)
        } else if swatch == nil, let appearance = variant.appearance {
          Text(appearance.rawValue).font(IbudoTheme.swiftUIFont(size: 11)).opacity(0.6)
        } else {
          ThemeDots(colors: paint.dots)
        }
      }
      .themeRow(paint, isActive: isActive)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isActive ? .isSelected : [])
    // Without a swatch the row already says it in text.
    .accessibilityValue(swatch == nil ? "" : variant.appearance?.rawValue ?? "")
  }
}
