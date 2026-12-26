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
      current: { coordinator.resolution },
      pickedID: { configuration.current.config.appearance.pickedThemeID },
      save: { try await configuration.saveTheme($0, expected: try configuration.source()) },
      search: { try await client.search($0) },
      install: { try await coordinator.installOpenVSX($0, client: client) },
      update: { try await coordinator.updateOpenVSX($0, client: client) },
      reapply: { _ = await coordinator.pick($0) },
      delete: { try coordinator.deleteInstalled(localID: $0) })
  }
}

extension View {
  /// A scroll view as tall as its content, up to the theme list's cap.
  func themeListScroll() -> some View { modifier(ThemeListScroll()) }
}

private struct ThemeListScroll: ViewModifier {
  @State private var contentHeight = CGFloat.infinity

  func body(content: Content) -> some View {
    ScrollView {
      content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
    }
    .frame(height: min(contentHeight, IbudoTheme.scaled(300)))
  }
}

/// One Form row: the current theme, the scopes and search, then a list up to a capped height. The
/// list is lazy because Ghostty ships about 900 themes, which a grouped Form would not defer.
struct ThemePickerView: View {
  @Bindable var model: ThemePickerModel
  let configuration: AppConfigurationOwner
  @FocusState private var isSearchFocused: Bool
  /// Bumped when the list should be repositioned: the page opened, or the scope, search or filter
  /// changed. A list can only be scrolled on the update after its rows change.
  @State private var reveals = 0

  var body: some View {
    ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: IbudoTheme.scaled(8)) {
        if let current = model.currentRow { CurrentThemeBlock(row: current) }
        IbudoSegmentedControl(
          selection: model.tab,
          segments: [
            (.installed, title("Installed", .installed)), (.ghostty, title("Ghostty", .ghostty)),
            (.openVSX, "Open VSX"),
          ],
          fontSize: 12, accessibilityLabel: "Theme source",
          accessibilityIdentifier: "settings.theme.source"
        ) { model.tab = $0 }
        .frame(maxWidth: .infinity)
        search(proxy)
        if let error = model.error {
          Text(error).font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(IbudoTheme.error)
        }
        if model.tab == .openVSX {
          ThemePickerOpenVSXList(model: model) { isSearchFocused = true }
        } else {
          // Each scope has its own scroll view, so none inherits another's offset.
          list.id(model.tab).task(id: reveals) { reposition(proxy) }
        }
      }
    }
    .padding(.vertical, IbudoTheme.scaledExtra(4))
    .task { await model.open() }
    .onChange(of: model.openCount) { reveals += 1 }
    .onChange(of: model.tab) { reveals += 1 }
    .onChange(of: model.query) { reveals += 1 }
    .onChange(of: model.appearance) { reveals += 1 }
    // The block and the check mark follow the applied theme: a saved pick, or macOS switching
    // between light and dark.
    .onChange(of: AppThemeCoordinator.shared.resolution) { model.refreshActive() }
    .onChange(of: configuration.themeFilesRevision) { Task { await model.load() } }
  }

  private func search(_ proxy: ScrollViewProxy) -> some View {
    let prompt =
      switch model.tab {
      case .installed: "Search installed themes"
      case .ghostty: "Search Ghostty themes"
      case .openVSX: "Search Open VSX"
      }
    return HStack(spacing: IbudoTheme.scaled(8)) {
      // A grouped Form shows a TextField's title as a row label and right-aligns its text.
      TextField(prompt, text: $model.query, prompt: Text(prompt))
        .labelsHidden().multilineTextAlignment(.leading).textFieldStyle(.roundedBorder)
        .focused($isSearchFocused)
        .onKeyPress(.upArrow) { step(by: -1, proxy) }
        .onKeyPress(.downArrow) { step(by: 1, proxy) }
      IbudoSegmentedControl(
        selection: model.appearance,
        segments: [(nil, "All"), (.dark, "Dark"), (.light, "Light")],
        fontSize: 12, accessibilityLabel: "Theme appearance",
        accessibilityIdentifier: "settings.theme.appearance"
      ) { model.appearance = $0 }
      .fixedSize()
    }
  }

  /// Centres the current theme when nothing is searched for and it is listed, else shows the top: a
  /// shortened list would keep its old offset and show the last matches.
  private func reposition(_ proxy: ScrollViewProxy) {
    let rows = model.rows
    if model.query.isEmpty, let current = model.currentRow, rows.contains(where: model.isActive) {
      proxy.scrollTo(current.id, anchor: .center)
    } else if let first = rows.first {
      proxy.scrollTo(first.id, anchor: .top)
    }
  }

  private func step(by offset: Int, _ proxy: ScrollViewProxy) -> KeyPress.Result {
    if let row = model.step(by: offset) { proxy.scrollTo(row.id) }
    return .handled
  }

  private func title(_ name: String, _ tab: ThemePickerModel.Tab) -> String {
    model.count(of: tab).map { "\(name) \($0)" } ?? name
  }

  private var list: some View {
    let rows = model.rows
    return LazyVStack(spacing: IbudoTheme.scaled(4)) {
      ForEach(rows) { row in
        ThemeRowView(model: model, row: row) { isSearchFocused = true }
      }
      if rows.isEmpty {
        Text(model.isLoaded ? "No themes match." : "Loading themes…")
          .font(IbudoTheme.swiftUIFont(size: 12)).foregroundStyle(IbudoTheme.secondaryText)
          .padding(IbudoTheme.scaled(12))
      }
    }
    .themeListScroll()
  }
}

private struct CurrentThemeBlock: View {
  let row: ThemePickerModel.Row

  var body: some View {
    let paint = ThemePaint(row.swatch)
    let facts = [row.subtitle, row.appearance?.rawValue].compactMap { $0 }
    HStack(spacing: IbudoTheme.scaled(12)) {
      VStack(alignment: .leading, spacing: IbudoTheme.scaled(2)) {
        // The blank text keeps the height when a long name shrinks to fit the width.
        ZStack(alignment: .leading) {
          Text(" ")
          Text(row.title).lineLimit(1).minimumScaleFactor(0.7)
        }
        .font(IbudoTheme.swiftUIFont(size: 20, weight: .bold))
        .fixedSize(horizontal: false, vertical: true)
        Text((["Current theme"] + facts).joined(separator: " · "))
          .font(IbudoTheme.swiftUIFont(size: 11)).opacity(0.65)
          .lineLimit(1).truncationMode(.middle)
      }
      Spacer(minLength: IbudoTheme.scaled(8))
      ThemeDots(colors: paint.dots, size: 18)
    }
    .padding(IbudoTheme.scaled(14))
    .themePainted(paint)
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isStaticText)
    .accessibilityLabel((["Current theme", row.title] + facts).joined(separator: ", "))
    .accessibilityIdentifier("settings.theme.current")
  }
}

/// A listed theme, painted in its own colours.
struct ThemeRowView: View {
  let model: ThemePickerModel
  let row: ThemePickerModel.Row
  /// Runs on a click, ahead of picking the theme.
  let clicked: () -> Void
  @State private var isHovered = false

  var body: some View {
    let paint = ThemePaint(row.swatch)
    let isActive = model.isActive(row)
    let isUpdating = model.isUpdating(row)
    // Only rows that can be deleted can be updated.
    let canEdit = model.canDelete(row) && !isUpdating
    let showsActions = isHovered && canEdit
    Button {
      clicked()
      model.pick(row)
    } label: {
      HStack(spacing: IbudoTheme.scaled(8)) {
        if isActive { Image(systemName: "checkmark") }
        Text(row.title).lineLimit(1).layoutPriority(1)
        if row.pick == .default, let subtitle = row.subtitle {
          Text(subtitle).font(IbudoTheme.swiftUIFont(size: 11)).opacity(0.6).lineLimit(1)
        }
        Spacer(minLength: IbudoTheme.scaled(8))
        if isUpdating {
          Text("updating…").font(IbudoTheme.swiftUIFont(size: 11)).opacity(0.6).fixedSize()
        } else {
          ThemeDots(colors: paint.dots).opacity(showsActions ? 0 : 1)
        }
      }
      .themeRow(paint, isActive: isActive)
    }
    .buttonStyle(.plain)
    // Sits over the dots, which hide while it shows.
    .overlay(alignment: .trailing) {
      if showsActions {
        HStack(spacing: IbudoTheme.scaled(6)) {
          Button(action: update) { Image(systemName: "arrow.clockwise") }
            .help("Update Theme").accessibilityLabel("Update Theme")
          Button(action: delete) { Image(systemName: "trash") }
            .help("Delete Theme").accessibilityLabel("Delete Theme")
        }
        .buttonStyle(.plain).foregroundStyle(paint.text)
        .padding(.trailing, IbudoTheme.scaled(12))
      }
    }
    .onHover { isHovered = $0 }
    .help(row.subtitle ?? "")
    .contextMenu {
      if canEdit {
        Button("Update Theme", action: update)
        Button("Delete Theme", role: .destructive, action: delete)
      }
    }
    .accessibilityAddTraits(isActive ? .isSelected : [])
    .accessibilityValue(row.appearance?.rawValue ?? "")
  }

  private func update() { Task { await model.update(row) } }

  private func delete() { Task { await model.delete(row) } }
}

/// What a theme's swatch paints: its background, its text colour and its dots. Plain when the
/// colours are not known.
struct ThemePaint {
  let background: Color
  let text: Color
  let dots: [ThemeColor]

  @MainActor init(_ swatch: [ThemeColor]?) {
    let colors = swatch ?? []
    background = colors.first.map { Color($0) } ?? .clear
    text = colors.dropFirst().first.map { Color($0) } ?? IbudoTheme.foreground
    dots = Array(colors.dropFirst(2))
  }
}

struct ThemeDots: View {
  let colors: [ThemeColor]
  var size: CGFloat = 10

  var body: some View {
    HStack(spacing: IbudoTheme.scaled(size * 0.5)) {
      ForEach(Array(colors.enumerated()), id: \.offset) { _, color in
        Circle().fill(Color(color))
          .frame(width: IbudoTheme.scaled(size), height: IbudoTheme.scaled(size))
      }
    }
  }
}

extension View {
  /// The shape every theme row shares.
  @MainActor func themeRow(_ paint: ThemePaint, isActive: Bool) -> some View {
    font(IbudoTheme.swiftUIFont(size: 13))
      .padding(.horizontal, IbudoTheme.scaled(12)).padding(.vertical, IbudoTheme.scaled(7))
      .themePainted(paint, isActive: isActive)
      .contentShape(Rectangle())
      .chromeAnimation(value: isActive)
  }

  /// The hairline comes from the text colour, so a theme matching the card behind it still shows.
  @MainActor func themePainted(_ paint: ThemePaint, isActive: Bool = false) -> some View {
    let shape = RoundedRectangle(cornerRadius: 6)
    return foregroundStyle(paint.text)
      .background(paint.background, in: shape)
      .overlay {
        shape.strokeBorder(
          isActive ? IbudoTheme.accent : paint.text.opacity(0.15), lineWidth: isActive ? 2 : 1)
      }
  }
}
