import IbudoAppShell
import IbudoCommands
import IbudoCore
import SwiftUI

/// A grouped form as tall as its content, for the sections around the keybinding list.
struct StaticSettingsForm<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    Form { content }.formStyle(.grouped).scrollDisabled(true).scrollContentBackground(.hidden)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// The filter and search, kept above the scrolling page so they stay in place.
struct KeybindingFilterRow: View {
  @Bindable var navigation: SettingsNavigationModel

  var body: some View {
    // Large interface text in a narrow window puts the search on its own line.
    ViewThatFits(in: .horizontal) {
      HStack(spacing: IbudoTheme.scaled(12)) {
        filter
        search
          .frame(minWidth: IbudoTheme.scaled(100), maxWidth: IbudoTheme.scaled(220))
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
      VStack(alignment: .leading, spacing: IbudoTheme.scaled(6)) {
        filter
        search
      }
    }
    // Lines up with the edges of the grouped form's cards.
    .padding(.horizontal, 20).padding(.vertical, IbudoTheme.scaled(8))
  }

  private var filter: some View {
    IbudoSegmentedControl(
      selection: navigation.keybindingFilter,
      segments: [(.withKeybinding, "With a keybinding"), (.allActions, "All actions")],
      accessibilityLabel: "Actions to show",
      accessibilityIdentifier: "settings.keybindings.filter"
    ) { navigation.keybindingFilter = $0 }
    .fixedSize()
  }

  private var search: some View {
    TextField("Search", text: $navigation.keybindingSearch, prompt: Text("Search"))
      .labelsHidden().textFieldStyle(.roundedBorder)
      .accessibilityLabel("Search keybindings")
      .accessibilityIdentifier("settings.keybindings.search")
  }
}

/// The page under the filter row. It is a lazy stack rather than the grouped form the other pages
/// use, because a form builds every row again on each search.
struct KeybindingsSettingsView<Settings: View>: View {
  static var settingsAnchor: String { "keybindings.settings" }
  let routing: CommandRoutingRuntime
  let navigation: SettingsNavigationModel
  @ViewBuilder let settings: Settings

  var body: some View {
    let leader = routing.shortcutMap.configuredLeader
    let results = routing.shortcutState.keymap.map {
      KeybindingList(
        keymap: $0, registry: routing.registry, diagnostics: routing.diagnostics,
        conflicts: routing.conflictDiagnostics
      ).results(filter: navigation.keybindingFilter, search: navigation.keybindingSearch)
    }
    GeometryReader { page in
      ScrollView {
        VStack(spacing: 0) {
          LazyVStack(alignment: .leading, spacing: 0) {
            if let results {
              ForEach(results.sections) { section in
                // Matches the grouped form on the other pages, with shorter rows because there are many.
                SettingsSectionHeader(section.topic.rawValue)
                  .padding(.horizontal, 10).padding(.bottom, 10)
                  .padding(.top, section.id == results.sections.first?.id ? 20 : 29)
                ForEach(section.rows) { row in
                  let first = row.id == section.rows.first?.id
                  let last = row.id == section.rows.last?.id
                  KeybindingRowView(row: row, leader: leader)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .overlay(alignment: .top) { if !first { Divider().padding(.horizontal, 10) } }
                    .background(
                      IbudoTheme.foreground.opacity(0.03),
                      in: UnevenRoundedRectangle(
                        topLeadingRadius: first ? 12 : 0, bottomLeadingRadius: last ? 12 : 0,
                        bottomTrailingRadius: last ? 12 : 0, topTrailingRadius: first ? 12 : 0))
                }
              }
              if results.moreWithoutKeybinding > 0 {
                moreButton(results).padding(10)
              } else if results.sections.isEmpty {
                Text("No action or place with that name.").foregroundStyle(IbudoTheme.secondaryText)
                  .padding(10)
              }
            }
          }
          .padding(.horizontal, 20)
          if navigation.keybindingSearch.isEmpty {
            StaticSettingsForm { settings }.id(Self.settingsAnchor)
          }
        }
        // A scroll bar that is always shown narrows the content. The form lets it cover the margin
        // instead, so the cards keep their edge.
        .frame(width: page.size.width)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  private func moreButton(_ results: KeybindingResults) -> some View {
    let count = results.moreWithoutKeybinding
    let actions =
      results.sections.isEmpty ? "\(count) \(count == 1 ? "action" : "actions")" : "\(count) more"
    return Button {
      navigation.keybindingFilter = .allActions
    } label: {
      Text("\(actions) without a keybinding").underline()
        .font(IbudoTheme.swiftUIFont(size: 12)).foregroundStyle(IbudoTheme.secondaryText)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("settings.keybindings.more")
  }
}

private struct KeybindingRowView: View {
  let row: KeybindingRow
  let leader: ConfiguredLeaderShortcut?

  var body: some View {
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
      HStack(spacing: 0) {
        Text(row.title).lineLimit(1).truncationMode(.tail)
          .foregroundStyle(row.context == nil ? IbudoTheme.secondaryText : IbudoTheme.foreground)
          .help(row.title)
          .frame(minWidth: IbudoTheme.scaled(72), maxWidth: .infinity, alignment: .leading)
          .padding(.trailing, IbudoTheme.scaled(8))
        // Place and keys share one width: keys wider than their column take the place's spare
        // room instead of pushing the place out of line.
        HStack(spacing: 0) {
          Text(row.context?.placeName ?? "").lineLimit(1)
            .font(IbudoTheme.swiftUIFont(size: 12))
            // Everywhere is the usual place, so the narrower ones stand out.
            .foregroundStyle(
              row.context?.placeName == KeymapContext.workspace.placeName
                ? IbudoTheme.secondaryText : IbudoTheme.foreground
            )
            .frame(minWidth: IbudoTheme.scaled(40), alignment: .leading)
          Spacer(minLength: IbudoTheme.scaled(8))
          if let display = row.display(leader: leader) {
            CommandPaletteShortcutKeys(display: display)
          }
        }
        .frame(maxWidth: IbudoTheme.scaled(208))
        // Reserved for a reset control.
        Color.clear.frame(width: IbudoTheme.scaled(16), height: 1)
      }
      .frame(minHeight: IbudoTheme.scaled(20))
      if let problem = row.problemText {
        HStack(alignment: .firstTextBaseline, spacing: IbudoTheme.scaled(4)) {
          SettingsProblemIcon(color: IbudoTheme.warning)
          SettingsHelpText(problem, color: IbudoTheme.warning)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(row.accessibilityLabel(leader: leader))
    .accessibilityIdentifier("keybinding.\(row.id)")
  }
}
