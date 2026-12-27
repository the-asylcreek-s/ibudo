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
  let editor: KeybindingsEditor
  @ViewBuilder let settings: Settings
  @FocusState private var focusedRow: String?

  var body: some View {
    let leader = routing.shortcutMap.configuredLeader
    let edits = editor.edits
    let results = edits?.list.results(
      filter: navigation.keybindingFilter, search: navigation.keybindingSearch)
    let resets = edits?.resets() ?? [:]
    let isBroken = editor.isBroken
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
                let items = items(in: section)
                ForEach(items) { item in
                  let first = item.id == items.first?.id
                  let last = item.id == items.last?.id
                  KeybindingRowView(
                    item: item, leader: leader, editor: editor,
                    reset: item.isDraft ? nil : resets[item.row.id], isBroken: isBroken,
                    focus: $focusedRow
                  )
                  .padding(.horizontal, 10).padding(.vertical, 7)
                  .overlay(alignment: .top) { if !first { Divider().padding(.horizontal, 10) } }
                  .background(
                    IbudoTheme.foreground.opacity(editor.openID == item.id ? 0.07 : 0.03),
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
    .onChange(of: routing.shortcutRevision.value) { _, _ in editor.keymapChanged() }
    .onChange(of: isBroken) { _, isBroken in if isBroken { editor.cancel() } }
    .onChange(of: editor.focusRequest) { _, id in
      guard let id, id != KeybindingsEditor.leaderID else { return }
      focusedRow = id
      editor.focusRequest = nil
    }
  }

  /// A section's rows, with the draft row after the last one of its action.
  private func items(in section: KeybindingSection) -> [KeybindingItem] {
    var items = section.rows.map { KeybindingItem(row: $0, isDraft: false) }
    if let draft = editor.draft,
      let index = items.lastIndex(where: { $0.row.actionID == draft.actionID })
    {
      items.insert(KeybindingItem(row: draft, isDraft: true), at: index + 1)
    }
    return items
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

private struct KeybindingItem: Identifiable {
  let row: KeybindingRow
  let isDraft: Bool
  var id: String { isDraft ? "draft|\(row.id)" : row.id }
}

private struct KeybindingRowView: View {
  let item: KeybindingItem
  let leader: ConfiguredLeaderShortcut?
  let editor: KeybindingsEditor
  let reset: KeybindingReset?
  let isBroken: Bool
  let focus: FocusState<String?>.Binding

  private var row: KeybindingRow { item.row }

  var body: some View {
    let open = editor.openID == item.id ? editor.open : nil
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
      HStack(spacing: 0) {
        Text(row.title).lineLimit(1).truncationMode(.tail)
          .foregroundStyle(
            row.context == nil && open == nil ? IbudoTheme.secondaryText : IbudoTheme.foreground
          )
          .help(row.title)
          .frame(minWidth: IbudoTheme.scaled(72), maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
          .onTapGesture {
            // Only moves an open row here; the keys are what open one.
            if editor.openID != nil && editor.openID != item.id { editor.record(row.id) }
          }
          // A text publishes its label as its value, which leaves the element unnamed.
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(row.accessibilityLabel(leader: leader))
          .accessibilityIdentifier("keybinding.\(item.id)")
          .padding(.trailing, IbudoTheme.scaled(8))
        // Place and keys share one width: keys wider than their column take the place's spare
        // room instead of pushing the place out of line.
        HStack(spacing: 0) {
          Group {
            if let place = open?.place ?? row.context {
              KeybindingPlaceMenu(place: place, sendsKey: row.actionID == "input.send_key") {
                editor.setPlace($0, id: item.id)
              }
              .disabled(isBroken)
              .accessibilityLabel("\(row.title) works in \(place.placeName)")
              .accessibilityIdentifier("keybinding.place.\(item.id)")
            }
          }
          .frame(minWidth: IbudoTheme.scaled(40), alignment: .leading)
          Spacer(minLength: IbudoTheme.scaled(8))
          keys(open)
        }
        .frame(maxWidth: IbudoTheme.scaled(208))
        resetSlot
      }
      .frame(minHeight: IbudoTheme.scaled(20))
      if let problem = row.problemText, !item.isDraft {
        HStack(alignment: .firstTextBaseline, spacing: IbudoTheme.scaled(4)) {
          SettingsProblemIcon(color: IbudoTheme.warning)
          SettingsHelpText(problem, color: IbudoTheme.warning)
            .fixedSize(horizontal: false, vertical: true)
        }
        // The title's label already says it.
        .accessibilityHidden(true)
      }
      if let open {
        KeybindingStrip(editor: editor, open: open, reset: reset)
          .padding(.top, IbudoTheme.scaled(4))
      }
    }
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder private func keys(_ open: KeybindingsEditor.Open?) -> some View {
    Group {
      if let open {
        Button {
          if item.isDraft { editor.cancel(restoringFocus: true) } else { editor.record(row.id) }
        } label: {
          KeybindingKeysBox(open: open, leader: leader)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop recording keys for \(row.title)")
      } else if let display = row.display(leader: leader) {
        Button {
          editor.record(row.id)
        } label: {
          CommandPaletteShortcutKeys(display: display).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Change keys for \(row.title)")
      } else {
        Button {
          editor.record(row.id)
        } label: {
          Text("Add").font(IbudoTheme.swiftUIFont(size: 11))
        }
        .controlSize(.small)
        .accessibilityLabel("Add keys for \(row.title)")
      }
    }
    .focused(focus, equals: item.id)
    .disabled(isBroken)
    .accessibilityIdentifier("keybinding.keys.\(item.id)")
  }

  /// Held empty on rows without the icon, so that keys stay in line.
  private var resetSlot: some View {
    Group {
      if let reset {
        SettingsResetButton(
          help: reset.label, label: reset.accessibilityLabel,
          identifier: "keybinding.reset.\(row.id)"
        ) {
          editor.reset(row.id)
        }
        .disabled(isBroken)
      } else {
        Color.clear.frame(height: 1)
      }
    }
    .frame(width: IbudoTheme.scaled(16))
  }
}
