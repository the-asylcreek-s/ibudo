import IbudoAppShell
import IbudoCore
import SwiftUI

/// The Open VSX tab: search results grouped under one header per extension. A tap installs and
/// picks the theme.
struct ThemePickerOpenVSXList: View {
  let model: ThemePickerModel
  /// The last results, kept on screen (dimmed) while the next search runs.
  @State private var previousResults: [OpenVSXExtension] = []

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      switch model.searchState {
      case .idle: note("Type to search Open VSX themes")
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

  private func results(_ extensions: [OpenVSXExtension], isStale: Bool) -> some View {
    ForEach(extensions) { item in
      Group {
        Text(item.headerText).font(IbudoTheme.swiftUIFont(size: 11))
          .foregroundStyle(IbudoTheme.secondaryText).lineLimit(1)
          .padding(.horizontal, IbudoTheme.scaled(8))
          .padding(.top, IbudoTheme.scaled(10)).padding(.bottom, IbudoTheme.scaled(2))
        ForEach(item.variants) { variant in
          VariantRow(
            variant: variant, isActive: model.isActive(variant),
            isFetching: model.fetching.contains(variant.id),
            error: model.variantErrors[variant.id]
          ) { Task { await model.choose(variant) } }
        }
      }
      .chromeOpacity(isStale ? 0.5 : 1)
    }
  }

  private func note(_ text: String, color: Color = IbudoTheme.secondaryText) -> some View {
    Text(text).font(IbudoTheme.swiftUIFont(size: 12)).foregroundStyle(color)
      .padding(IbudoTheme.scaled(12))
  }
}

private struct VariantRow: View {
  let variant: OpenVSXVariant
  let isActive: Bool
  let isFetching: Bool
  let error: String?
  let choose: () -> Void

  var body: some View {
    Button(action: choose) {
      HStack(spacing: IbudoTheme.scaled(8)) {
        Image(systemName: "checkmark").foregroundStyle(IbudoTheme.accent)
          .opacity(isActive ? 1 : 0)
        VStack(alignment: .leading, spacing: IbudoTheme.scaled(2)) {
          Text(variant.label).font(IbudoTheme.swiftUIFont(size: 13)).lineLimit(1)
          if let error {
            Text(error).font(IbudoTheme.swiftUIFont(size: 11))
              .foregroundStyle(IbudoTheme.error).lineLimit(1)
          }
        }
        Spacer(minLength: IbudoTheme.scaled(8))
        Text(isFetching ? "fetching…" : variant.appearance?.rawValue ?? "")
          .font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(IbudoTheme.secondaryText)
      }
      .padding(.horizontal, IbudoTheme.scaled(8)).padding(.vertical, IbudoTheme.scaled(5))
      .background(isActive ? IbudoTheme.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 6))
      .contentShape(Rectangle())
      .chromeAnimation(value: isActive)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isActive ? .isSelected : [])
  }
}
