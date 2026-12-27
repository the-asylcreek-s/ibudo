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
                let sendsKeys = section.topic == .sendKeys
                // Matches the grouped form on the other pages, with shorter rows because there are many.
                SettingsSectionHeader(section.topic.rawValue)
                  .padding(.horizontal, 10).padding(.bottom, sendsKeys ? 3 : 10)
                  .padding(.top, section.id == results.sections.first?.id ? 20 : 29)
                if sendsKeys {
                  SettingsHelpText("You press one key and the terminal gets another.")
                    .padding(.horizontal, 10).padding(.bottom, 10)
                }
                let items = items(in: section)
                ForEach(items) { item in
                  KeybindingRowView(
                    item: item, leader: leader, editor: editor,
                    reset: item.isDraft ? nil : resets[item.row.id], isBroken: isBroken,
                    focus: $focusedRow
                  )
                  .keybindingCardRow(
                    first: item.id == items.first?.id,
                    last: !sendsKeys && item.id == items.last?.id,
                    isOpen: editor.openID == item.id)
                }
                if sendsKeys {
                  KeybindingAddSendKeyRow(
                    editor: editor, leader: leader, isBroken: isBroken, focus: $focusedRow
                  )
                  .keybindingCardRow(
                    first: items.isEmpty, last: true,
                    isOpen: editor.openID == KeybindingsEditor.newSendID
                  )
                  .id(KeybindingsEditor.newSendID)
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
        title(open)
          // A sent key's caps can't shrink, so they set their own minimum.
          .frame(
            minWidth: row.sentKey == nil ? IbudoTheme.scaled(72) : nil, maxWidth: .infinity,
            alignment: .leading
          )
          .contentShape(Rectangle())
          .onTapGesture {
            // Only moves an open row here; the keys are what open one.
            if editor.openID != nil && editor.openID != item.id { editor.record(row.id) }
          }
          .padding(.trailing, IbudoTheme.scaled(8))
        KeybindingColumns {
          if let place = open?.place ?? row.context {
            KeybindingPlaceMenu(place: place, sendsKey: row.actionID == "input.send_key") {
              editor.setPlace($0, id: item.id)
            }
            .disabled(isBroken)
            .accessibilityLabel("\(row.spokenTitle) works in \(place.placeName)")
            .accessibilityIdentifier("keybinding.place.\(item.id)")
          }
        } keys: {
          keys(open.flatMap { $0.editsSentKey ? nil : $0 })
        } reset: {
          resetIcon
        }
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

  /// The action's name, or "Send" and the key that is sent.
  private func title(_ open: KeybindingsEditor.Open?) -> some View {
    HStack(spacing: IbudoTheme.scaled(8)) {
      Text(row.sentKey == nil ? row.title : "Send").lineLimit(1).truncationMode(.tail)
        .fixedSize(horizontal: row.sentKey != nil, vertical: false)
        .foregroundStyle(
          row.context == nil && open == nil ? IbudoTheme.secondaryText : IbudoTheme.foreground
        )
        .help(row.title)
        .accessibilityLabel(row.accessibilityLabel(leader: leader))
        .accessibilityIdentifier("keybinding.\(item.id)")
      if let sent = row.sentKey {
        sentButton(sent, open.flatMap { $0.editsSentKey ? $0 : nil })
      }
    }
  }

  private func sentButton(_ key: InputKeyStroke, _ recording: KeybindingsEditor.Open?)
    -> some View
  {
    let display = ShortcutDisplay(sending: key)
    return Button {
      editor.recordSent(row.id)
    } label: {
      if let recording {
        KeybindingKeysBox(open: recording, leader: leader)
      } else {
        CommandPaletteShortcutKeys(display: display).contentShape(Rectangle())
      }
    }
    .buttonStyle(.plain)
    .disabled(isBroken)
    .accessibilityLabel(
      recording == nil
        ? "Change the key it sends, now \(display.spokenText)" : "Stop recording the key to send"
    )
    .accessibilityIdentifier("keybinding.sent.\(item.id)")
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
        .accessibilityLabel("Stop recording keys for \(row.spokenTitle)")
      } else if let display = row.display(leader: leader) {
        Button {
          editor.record(row.id)
        } label: {
          CommandPaletteShortcutKeys(display: display).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Change keys for \(row.spokenTitle)")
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

  @ViewBuilder private var resetIcon: some View {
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
}

/// A row's place and keys, then the room for its reset icon.
private struct KeybindingColumns<Place: View, Keys: View, Reset: View>: View {
  @ViewBuilder let place: Place
  @ViewBuilder let keys: Keys
  @ViewBuilder let reset: Reset

  var body: some View {
    // Place and keys share one width: keys wider than their column take the place's spare
    // room instead of pushing the place out of line.
    HStack(spacing: 0) {
      Group { place }
        .frame(minWidth: IbudoTheme.scaled(40), alignment: .leading)
      Spacer(minLength: IbudoTheme.scaled(8))
      keys
    }
    // Room for the longest place beside the box that asks for keys, in a wide font.
    .frame(maxWidth: IbudoTheme.scaled(216))
    // Held on rows without the icon, so that keys stay in line.
    Group { reset }
      .frame(width: IbudoTheme.scaled(16))
  }
}

/// The end of Send keys: "Add a key", or the row that asks for the key to send and then the keys.
private struct KeybindingAddSendKeyRow: View {
  let editor: KeybindingsEditor
  let leader: ConfiguredLeaderShortcut?
  let isBroken: Bool
  let focus: FocusState<String?>.Binding

  private let id = KeybindingsEditor.newSendID

  var body: some View {
    if editor.openID == id, let open = editor.open {
      openRow(open)
    } else {
      Button {
        editor.addSendKey()
      } label: {
        Text("＋ Add a key").foregroundStyle(IbudoTheme.secondaryText)
          .frame(maxWidth: .infinity, minHeight: IbudoTheme.scaled(20), alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focused(focus, equals: id)
      .disabled(isBroken)
      .accessibilityLabel("Add a key")
      .accessibilityIdentifier("keybinding.addSendKey")
    }
  }

  private func openRow(_ open: KeybindingsEditor.Open) -> some View {
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
      HStack(spacing: 0) {
        HStack(spacing: IbudoTheme.scaled(8)) {
          Text("Send").fixedSize()
            .accessibilityLabel(open.name)
            .accessibilityIdentifier("keybinding.\(id)")
          if open.editsSentKey {
            Button {
              editor.addSendKey()
            } label: {
              KeybindingKeysBox(open: open, leader: leader)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop recording the key to send")
            .accessibilityIdentifier("keybinding.sent.\(id)")
          } else if let sent = open.sent {
            CommandPaletteShortcutKeys(display: ShortcutDisplay(sending: sent))
              .accessibilityHidden(true)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, IbudoTheme.scaled(8))
        KeybindingColumns {
          KeybindingPlaceMenu(place: open.place, sendsKey: true) { editor.setPlace($0, id: id) }
            .accessibilityLabel("\(open.name) works in \(open.place.placeName)")
            .accessibilityIdentifier("keybinding.place.\(id)")
        } keys: {
          if open.editsSentKey {
            thenTheKeys
          } else {
            Button {
              editor.cancel(restoringFocus: true)
            } label: {
              KeybindingKeysBox(open: open, leader: leader)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop recording keys for \(open.name)")
            .accessibilityIdentifier("keybinding.keys.\(id)")
          }
        } reset: {
          Color.clear.frame(height: 1)
        }
      }
      .frame(minHeight: IbudoTheme.scaled(20))
      KeybindingStrip(editor: editor, open: open)
        .padding(.top, IbudoTheme.scaled(4))
    }
    .accessibilityElement(children: .contain)
  }

  /// Where the keys will go, once there is a key to send.
  private var thenTheKeys: some View {
    Text("then the keys").font(IbudoTheme.swiftUIFont(size: 12))
      .foregroundStyle(IbudoTheme.tertiaryText).lineLimit(1).fixedSize()
      .padding(.horizontal, IbudoTheme.scaled(8))
      .frame(minHeight: IbudoTheme.scaled(24))
      .overlay {
        RoundedRectangle(cornerRadius: 6)
          .strokeBorder(IbudoTheme.foreground.opacity(0.25), style: StrokeStyle(dash: [3, 3]))
      }
  }
}

extension View {
  /// One row of a section's card, which is drawn a row at a time because the list is lazy.
  fileprivate func keybindingCardRow(first: Bool, last: Bool, isOpen: Bool) -> some View {
    padding(.horizontal, 10).padding(.vertical, 7)
      .overlay(alignment: .top) { if !first { Divider().padding(.horizontal, 10) } }
      .background(
        IbudoTheme.foreground.opacity(isOpen ? 0.07 : 0.03),
        in: UnevenRoundedRectangle(
          topLeadingRadius: first ? 12 : 0, bottomLeadingRadius: last ? 12 : 0,
          bottomTrailingRadius: last ? 12 : 0, topTrailingRadius: first ? 12 : 0))
  }
}
