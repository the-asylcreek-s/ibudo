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

/// The search and its filter, kept above the scrolling page so they stay in place.
struct KeybindingSearchBar: View {
  @Bindable var navigation: SettingsNavigationModel
  @FocusState private var isFocused: Bool

  private var filter: KeybindingFilter { navigation.keybindingFilter }

  var body: some View {
    HStack(spacing: IbudoTheme.scaled(8)) {
      Image(systemName: "magnifyingglass")
        .font(IbudoTheme.iconFont(size: 12)).foregroundStyle(IbudoTheme.secondaryText)
        .accessibilityHidden(true)
      if filter != .all { chip }
      TextField(
        "Search keybindings", text: $navigation.keybindingSearch,
        prompt: Text("Search by action, place or keys")
      )
      .labelsHidden().textFieldStyle(.plain).focused($isFocused)
      .accessibilityIdentifier("settings.keybindings.search")
      filterMenu
    }
    .padding(.leading, IbudoTheme.scaled(11)).padding(.trailing, IbudoTheme.scaled(5))
    .frame(minHeight: IbudoTheme.scaled(34))
    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 9))
    .overlay {
      RoundedRectangle(cornerRadius: 9).strokeBorder(
        isFocused ? IbudoTheme.accent : IbudoTheme.foreground.opacity(0.16))
    }
    // Lines up with the edges of the grouped form's cards.
    .padding(.horizontal, 20).padding(.vertical, IbudoTheme.scaled(8))
  }

  private var filterMenu: some View {
    IbudoMenuButton(items: {
      KeybindingFilter.allCases.map { offered in
        .action(title: offered.title, isSelected: offered == filter) {
          navigation.keybindingFilter = offered
        }
      }
    }) {
      Image(systemName: "line.3.horizontal.decrease")
        .font(IbudoTheme.iconFont(size: 12, weight: .medium))
        .foregroundStyle(filter == .all ? IbudoTheme.secondaryText : IbudoTheme.accent)
        .frame(width: IbudoTheme.scaled(28), height: IbudoTheme.scaled(24))
    }
    .help("Choose which actions to show")
    .accessibilityLabel("Actions to show, now \(filter.title)")
    .accessibilityIdentifier("settings.keybindings.filter")
  }

  private var chip: some View {
    HStack(spacing: IbudoTheme.scaled(4)) {
      Text(filter.title).font(IbudoTheme.swiftUIFont(size: 12)).lineLimit(1).fixedSize()
      Button {
        navigation.keybindingFilter = .all
      } label: {
        Image(systemName: "xmark").font(IbudoTheme.iconFont(size: 8, weight: .bold))
          .frame(width: IbudoTheme.scaled(14), height: IbudoTheme.scaled(14))
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Show all actions")
      .accessibilityLabel("Show all actions")
      .accessibilityIdentifier("settings.keybindings.filter.clear")
    }
    .padding(.leading, IbudoTheme.scaled(7)).padding(.trailing, IbudoTheme.scaled(3))
    .padding(.vertical, IbudoTheme.scaled(2))
    .background(IbudoTheme.accent.opacity(0.16), in: .rect(cornerRadius: 5))
  }
}

/// The page under the search bar. It is a lazy stack rather than the grouped form the other pages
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
    let note = editor.note
    let sections = edits?.sections(
      filter: navigation.keybindingFilter, search: navigation.keybindingSearch,
      keeping: [note?.rowID, editor.draft?.id ?? editor.openID].compactMap { $0 })
    let resets = edits?.resets() ?? [:]
    let isBroken = editor.isBroken
    GeometryReader { page in
      ScrollView {
        VStack(spacing: 0) {
          LazyVStack(alignment: .leading, spacing: 0) {
            if let sections {
              ForEach(sections) { section in
                let sendsKeys = section.topic == .sendKeys
                // Matches the grouped form on the other pages, with shorter rows because there are many.
                SettingsSectionHeader(section.topic.rawValue)
                  .padding(.horizontal, 10).padding(.bottom, sendsKeys ? 3 : 10)
                  .padding(.top, section.id == sections.first?.id ? 20 : 29)
                if sendsKeys {
                  SettingsHelpText("You press one key and the terminal gets another.")
                    .padding(.horizontal, 10).padding(.bottom, 10)
                }
                let items = items(in: section)
                ForEach(items) { item in
                  let isOpen = editor.openID == item.id
                  let itsNote = isOpen || note?.rowID != item.id ? nil : note
                  KeybindingRowView(
                    item: item, leader: leader, editor: editor,
                    reset: item.isDraft ? nil : resets[item.row.id], note: itsNote,
                    isBroken: isBroken, focus: $focusedRow
                  )
                  .keybindingCardRow(
                    first: item.id == items.first?.id,
                    last: !sendsKeys && item.id == items.last?.id,
                    isOpen: isOpen, isChanged: itsNote != nil)
                }
                if sendsKeys {
                  let id = KeybindingsEditor.newSendID
                  let isOpen = editor.openID == id
                  let itsNote = isOpen || note?.rowID != id ? nil : note
                  KeybindingAddSendKeyRow(
                    editor: editor, leader: leader, note: itsNote, isBroken: isBroken,
                    focus: $focusedRow
                  )
                  .keybindingCardRow(
                    first: items.isEmpty, last: true, isOpen: isOpen, isChanged: itsNote != nil
                  )
                  .id(id)
                }
              }
              if sections.isEmpty {
                Text(
                  navigation.keybindingSearch.isEmpty
                    ? "You haven't changed any keybindings." : "No action, place or keys match."
                )
                .foregroundStyle(IbudoTheme.secondaryText).padding(10)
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

  /// A section's rows, with the draft under the row it was added from.
  private func items(in section: KeybindingSection) -> [KeybindingItem] {
    var items = section.rows.map { KeybindingItem(row: $0, isDraft: false) }
    if let draft = editor.draft,
      let index = items.firstIndex(where: { $0.row.id == draft.id })
    {
      items.insert(KeybindingItem(row: draft, isDraft: true), at: index + 1)
    }
    return items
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
  let note: KeybindingsEditor.Note?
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
        if let place = open?.place ?? row.context {
          KeybindingColumns {
            KeybindingPlaceMenu(place: place, places: row.places(with: place)) {
              editor.setPlace($0, id: item.id)
            }
            .disabled(isBroken)
            .accessibilityLabel("\(row.spokenTitle) works in \(place.placeName)")
            .accessibilityIdentifier("keybinding.place.\(item.id)")
          } keys: {
            keys(open.flatMap { $0.editsSentKey ? nil : $0 })
          }
        } else {
          // Without a place, the name has its room too.
          keys(nil)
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
        KeybindingStrip(editor: editor, open: open)
          .padding(.top, IbudoTheme.scaled(4))
      } else if let note {
        KeybindingNoteLine(note: note) { editor.undo() }
      }
    }
    .accessibilityElement(children: .contain)
  }

  /// The action's name, or "Send" and the key that is sent, then the reset icon.
  private func title(_ open: KeybindingsEditor.Open?) -> some View {
    HStack(spacing: IbudoTheme.scaled(row.sentKey == nil ? 4 : 8)) {
      Text(row.sentKey == nil ? row.title : "Send").lineLimit(2).truncationMode(.tail)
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
      if let reset {
        SettingsResetButton(
          help: reset.label, label: reset.accessibilityLabel,
          identifier: "keybinding.reset.\(row.id)"
        ) {
          editor.reset(row.id)
        }
        .disabled(isBroken)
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
        KeybindingAddKeysButton { editor.record(row.id) }
          .accessibilityLabel("Add keys for \(row.title)")
      }
    }
    .focused(focus, equals: item.id)
    .disabled(isBroken)
    .accessibilityIdentifier("keybinding.keys.\(item.id)")
  }

}

/// A row's place and keys.
private struct KeybindingColumns<Place: View, Keys: View>: View {
  @ViewBuilder let place: Place
  @ViewBuilder let keys: Keys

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
  }
}

/// Quiet until the pointer is on it, because most actions have no keys.
private struct KeybindingAddKeysButton: View {
  let action: () -> Void
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      Text("Add keys").font(IbudoTheme.swiftUIFont(size: 12)).lineLimit(1).fixedSize()
        .foregroundStyle(isHovered ? IbudoTheme.foreground : IbudoTheme.tertiaryText)
        .padding(.horizontal, IbudoTheme.scaled(8))
        .frame(minHeight: IbudoTheme.scaled(20))
        .overlay {
          RoundedRectangle(cornerRadius: 6)
            .strokeBorder(IbudoTheme.foreground.opacity(isHovered ? 0.25 : 0))
        }
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
  }
}

/// The end of Send keys: "Add a key", or the row that asks for the key to send and then the keys.
private struct KeybindingAddSendKeyRow: View {
  let editor: KeybindingsEditor
  let leader: ConfiguredLeaderShortcut?
  /// What is left to say when the row it is about is gone.
  let note: KeybindingsEditor.Note?
  let isBroken: Bool
  let focus: FocusState<String?>.Binding

  private let id = KeybindingsEditor.newSendID

  var body: some View {
    if editor.openID == id, let open = editor.open {
      openRow(open)
    } else {
      VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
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
        if let note { KeybindingNoteLine(note: note) { editor.undo() } }
      }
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
          KeybindingPlaceMenu(place: open.place, places: [.terminalPane, .sshPane]) {
            editor.setPlace($0, id: id)
          }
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
  fileprivate func keybindingCardRow(first: Bool, last: Bool, isOpen: Bool, isChanged: Bool)
    -> some View
  {
    let color =
      isChanged
      ? IbudoTheme.accent.opacity(0.08) : IbudoTheme.foreground.opacity(isOpen ? 0.07 : 0.03)
    return padding(.horizontal, 10).padding(.vertical, 7)
      .overlay(alignment: .top) { if !first { Divider().padding(.horizontal, 10) } }
      .background(
        color,
        in: UnevenRoundedRectangle(
          topLeadingRadius: first ? 12 : 0, bottomLeadingRadius: last ? 12 : 0,
          bottomTrailingRadius: last ? 12 : 0, topTrailingRadius: first ? 12 : 0))
  }
}
