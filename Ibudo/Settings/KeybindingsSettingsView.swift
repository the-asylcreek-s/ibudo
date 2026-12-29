import IbudoAppShell
import IbudoCommands
import IbudoCore
import SwiftUI

/// Hides the rows that scroll under the pinned search. The page has no colour of its own to cover
/// them with, because the window's glass shows through it.
private struct HiddenUnderSearch: ViewModifier {
  @State private var hiddenHeight: CGFloat = 0

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGFloat.self) {
        max(0, -$0.frame(in: .scrollView).minY)
      } action: {
        hiddenHeight = $0
      }
      .clipShape(Below(top: hiddenHeight))
  }

  private struct Below: Shape {
    let top: CGFloat

    func path(in rect: CGRect) -> Path {
      Path(
        CGRect(
          x: rect.minX, y: rect.minY + top, width: rect.width, height: max(0, rect.height - top)))
    }
  }
}

/// The search and its filter.
private struct KeybindingSearchBar: View {
  @Bindable var navigation: SettingsNavigationModel
  let focused: () -> Void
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
    .background(SettingsStyle.fieldFill, in: .rect(cornerRadius: 8))
    .overlay {
      RoundedRectangle(cornerRadius: 8).strokeBorder(
        isFocused ? IbudoTheme.accent : SettingsStyle.line)
    }
    .onChange(of: isFocused) { _, isFocused in if isFocused { focused() } }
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

/// The Keybindings page: its settings, then the list under a search that stays in view. The list is
/// lazy, unlike the other pages, which would build every row again on each search.
struct KeybindingsSettingsView<Settings: View>: View {
  private static var listID: String { "keybindings.list" }
  let routing: CommandRoutingRuntime
  let navigation: SettingsNavigationModel
  let editor: KeybindingsEditor
  @ViewBuilder let settings: Settings
  @FocusState private var focusedRow: String?
  @State private var isSearchBelowTop = true
  @State private var headerHeight: CGFloat = 0

  var body: some View {
    let edits = editor.edits
    let note = editor.note
    let sections = edits?.sections(
      filter: navigation.keybindingFilter, search: navigation.keybindingSearch,
      keeping: [note?.rowID, editor.draft?.id ?? editor.openID].compactMap { $0 })
    GeometryReader { page in
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            SettingsSections { settings }.padding(.horizontal, SettingsStyle.margin)
              .padding(.bottom, IbudoTheme.scaled(12))
            // Not a pinned section header of the list: a lazy one is made anew, and loses the
            // keyboard, when a search shortens a list that is scrolled far down.
            header(note: note, edits: edits) {
              if isSearchBelowTop { withAnimation { proxy.scrollTo(Self.listID, anchor: .top) } }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { headerHeight = $0 }
            .visualEffect { header, geometry in
              header.offset(y: max(0, -Self.belowTop(geometry)))
            }
            .onGeometryChange(for: Bool.self) {
              Self.belowTop($0) > 0
            } action: {
              isSearchBelowTop = $0
            }
            .zIndex(1)
            LazyVStack(alignment: .leading, spacing: 0) {
              if let sections { rows(sections, edits: edits, note: note) }
            }
            .buttonStyle(SettingsButtonStyle())
            .padding(.horizontal, SettingsStyle.margin)
            // A short list still leaves the search room to reach the top.
            .frame(minHeight: max(0, page.size.height - headerHeight), alignment: .top)
            .modifier(HiddenUnderSearch())
            .id(Self.listID)
          }
          .padding(.top, -headerHeight)
          .settingsPageWidth(page.size.width)
        }
        // Scrolling to a row stops below the search. The padding above takes the margin back.
        .contentMargins(.top, headerHeight, for: .scrollContent)
        .onChange(of: "\(navigation.keybindingFilter) \(navigation.keybindingSearch)") { _, _ in
          proxy.scrollTo(Self.listID, anchor: .top)
        }
        // Without an anchor, a row that already shows stays where it is.
        .onChange(of: editor.openID) { _, _ in
          // A lazy list only finds what is not drawn yet by the ID of its own items, the actions.
          if let id = editor.openActionID { proxy.scrollTo(id) }
        }
      }
    }
    .onChange(of: editor.focusRequest) { _, id in
      guard let id, id != KeybindingsEditor.leaderID else { return }
      focusedRow = id
      editor.focusRequest = nil
    }
  }

  /// How far the search's own place is below the top of the page. The margin for it is not part of
  /// the scroll view's space.
  nonisolated private static func belowTop(_ header: GeometryProxy) -> CGFloat {
    header.frame(in: .scrollView).minY + header.size.height
  }

  private func header(
    note: KeybindingsEditor.Note?, edits: KeybindingEdits?, focused: @escaping () -> Void
  ) -> some View {
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(6)) {
      KeybindingSearchBar(navigation: navigation, focused: focused)
      // Rows change a moment before a save is done, and its note comes after that.
      if let note, !editor.isSaving, !hasRow(note, edits: edits) {
        KeybindingNoteLine(note: note) { editor.undo() }
      }
    }
    .padding(.horizontal, SettingsStyle.margin).padding(.vertical, IbudoTheme.scaled(8))
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// Whether the page has the row that `note` belongs to.
  private func hasRow(_ note: KeybindingsEditor.Note, edits: KeybindingEdits?) -> Bool {
    switch note.rowID {
    case nil: false
    case KeybindingsEditor.leaderID, KeybindingsEditor.newSendID: true
    case let id?: edits?.row(id) != nil
    }
  }

  @ViewBuilder private func rows(
    _ sections: [KeybindingSection], edits: KeybindingEdits?, note: KeybindingsEditor.Note?
  ) -> some View {
    let leader = routing.shortcutMap.configuredLeader
    let resets = edits?.resets() ?? [:]
    let isBroken = editor.isBroken
    ForEach(sections) { section in
      let sendsKeys = section.topic == .sendKeys
      // Matches the other pages, with shorter rows because there are many.
      SettingsSectionHeader(section.topic.rawValue)
        .padding(.horizontal, 2).padding(.bottom, IbudoTheme.scaled(9))
        .padding(.top, IbudoTheme.scaled(section.id == sections.first?.id ? 10 : 26))
      if sendsKeys {
        SettingsHelpText("You press one key and the terminal gets another.")
          .padding(.horizontal, 2).padding(.bottom, IbudoTheme.scaled(9))
      }
      ForEach(section.actions) { action in
        let lines = lines(of: action)
        let itsNote = note.flatMap { note in
          lines.contains { $0.id == note.rowID } && note.rowID != editor.openID ? note : nil
        }
        KeybindingActionView(
          action: action, lines: lines, leader: leader, editor: editor, resets: resets,
          note: itsNote, isBroken: isBroken, focus: $focusedRow
        )
        .keybindingRow(
          first: action.id == section.actions.first?.id,
          last: !sendsKeys && action.id == section.actions.last?.id,
          isOpen: lines.contains { $0.id == editor.openID }, isChanged: itsNote != nil)
      }
      if sendsKeys {
        let id = KeybindingsEditor.newSendID
        let isOpen = editor.openID == id
        let itsNote = isOpen || note?.rowID != id ? nil : note
        KeybindingAddSendKeyRow(
          editor: editor, leader: leader, note: itsNote, isBroken: isBroken, focus: $focusedRow
        )
        .keybindingRow(
          first: section.actions.isEmpty, last: true, isOpen: isOpen, isChanged: itsNote != nil
        )
        .id(id)
      }
    }
    if sections.isEmpty {
      Text(
        navigation.keybindingSearch.isEmpty
          ? "You haven't changed any keybindings." : "No action, place or keys match."
      )
      .foregroundStyle(IbudoTheme.secondaryText).padding(.vertical, 10)
    }
  }

  /// An action's keybindings, with the one being added last.
  private func lines(of action: KeybindingAction) -> [KeybindingLine] {
    let lines = action.rows.map { KeybindingLine(row: $0) }
    guard let draft = editor.draft, action.rows.contains(where: { $0.id == draft.id }) else {
      return lines
    }
    return lines + [KeybindingLine(row: draft, isDraft: true)]
  }
}

private struct KeybindingLine: Identifiable {
  let row: KeybindingRow
  var isDraft = false
  var id: String { isDraft ? "draft|\(row.id)" : row.id }
}

/// An action, named on the first of its keybindings' lines.
private struct KeybindingActionView: View {
  let action: KeybindingAction
  let lines: [KeybindingLine]
  let leader: ConfiguredLeaderShortcut?
  let editor: KeybindingsEditor
  let resets: [KeybindingRow.ID: KeybindingReset]
  let note: KeybindingsEditor.Note?
  let isBroken: Bool
  let focus: FocusState<String?>.Binding

  var body: some View {
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(6)) {
      ForEach(lines) { line in
        KeybindingLineView(
          line: line, leader: leader, editor: editor,
          note: note?.rowID == line.id ? note : nil, isBroken: isBroken, focus: focus,
          isNamed: line.id == action.id,
          titleClicked: {
            // Only moves an open row here; the keys are what open one.
            guard let openID = editor.openID, !lines.contains(where: { $0.id == openID }) else {
              return
            }
            editor.record(line.row.id)
          }
        ) {
          controls
        }
      }
    }
  }

  @ViewBuilder private var controls: some View {
    if let row = action.rows.first(where: { resets[$0.id] != nil }), let reset = resets[row.id] {
      SettingsResetButton(
        help: reset.label, label: reset.accessibilityLabel,
        identifier: "keybinding.reset.\(row.id)"
      ) {
        editor.reset(row.id)
      }
      .disabled(isBroken)
    }
    if action.takesAnother {
      KeybindingAddButton(action: action, leader: leader) { editor.addAnother(action.id, in: $0) }
        .disabled(isBroken)
    }
  }
}

/// One keybinding of an action, or an action without one.
private struct KeybindingLineView<Controls: View>: View {
  let line: KeybindingLine
  let leader: ConfiguredLeaderShortcut?
  let editor: KeybindingsEditor
  let note: KeybindingsEditor.Note?
  let isBroken: Bool
  let focus: FocusState<String?>.Binding
  /// Whether the action's name and controls go on this line.
  let isNamed: Bool
  let titleClicked: () -> Void
  @ViewBuilder let controls: Controls

  private var row: KeybindingRow { line.row }
  private var name: String { row.sentKey == nil ? row.title : "Send" }

  var body: some View {
    let open = editor.openID == line.id ? editor.open : nil
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
      HStack(spacing: 0) {
        title(open)
          // A sent key's caps can't shrink, so they set their own minimum.
          .frame(
            minWidth: row.sentKey == nil ? IbudoTheme.scaled(72) : nil, maxWidth: .infinity,
            alignment: .leading
          )
          .contentShape(Rectangle())
          .onTapGesture(perform: titleClicked)
          .padding(.trailing, IbudoTheme.scaled(8))
        if let place = open?.place ?? row.context, row.shows(place) {
          KeybindingColumns {
            KeybindingPlaceMenu(place: place, places: row.places(with: place)) {
              editor.setPlace($0, id: line.id)
            }
            .disabled(isBroken)
            .accessibilityLabel("\(row.spokenTitle) works in \(place.placeName)")
            .accessibilityIdentifier("keybinding.place.\(line.id)")
          } keys: {
            keys(open.flatMap { $0.editsSentKey ? nil : $0 })
          }
        } else {
          // Without a place, the name has its room too.
          keys(open.flatMap { $0.editsSentKey ? nil : $0 })
        }
      }
      .frame(minHeight: IbudoTheme.scaled(20))
      if let problem = row.problemText, !line.isDraft {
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

  /// The action's name, or "Send" and the key that is sent, then the action's controls.
  private func title(_ open: KeybindingsEditor.Open?) -> some View {
    HStack(spacing: IbudoTheme.scaled(row.sentKey == nil ? 4 : 8)) {
      Text(isNamed ? name : " ").lineLimit(2).truncationMode(.tail)
        .fixedSize(horizontal: row.sentKey != nil, vertical: false)
        .foregroundStyle(
          row.context == nil && open == nil ? IbudoTheme.secondaryText : IbudoTheme.foreground
        )
        .help(row.title)
        // VoiceOver hears the name on every line.
        .accessibilityLabel(
          line.isDraft
            ? "Another keybinding for \(row.title)" : row.accessibilityLabel(leader: leader)
        )
        .accessibilityIdentifier("keybinding.\(line.id)")
      if let sent = row.sentKey {
        sentButton(sent, open.flatMap { $0.editsSentKey ? $0 : nil })
      }
      if isNamed { HStack(spacing: 0) { controls } }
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
    .accessibilityIdentifier("keybinding.sent.\(line.id)")
  }

  @ViewBuilder private func keys(_ open: KeybindingsEditor.Open?) -> some View {
    Group {
      if let open {
        Button {
          if line.isDraft { editor.cancel(restoringFocus: true) } else { editor.record(row.id) }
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
    .focused(focus, equals: line.id)
    .disabled(isBroken)
    .accessibilityIdentifier("keybinding.keys.\(line.id)")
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
  fileprivate func keybindingRow(first: Bool, last: Bool, isOpen: Bool, isChanged: Bool)
    -> some View
  {
    let top = first ? SettingsStyle.cardRadius : 0
    let bottom = last ? SettingsStyle.cardRadius : 0
    let shape = UnevenRoundedRectangle(
      topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom,
      topTrailingRadius: top)
    return padding(.vertical, IbudoTheme.scaled(8))
      .overlay(alignment: .top) { if !first { SettingsLine() } }
      .padding(.horizontal, SettingsStyle.cardPadding)
      .background(
        isChanged
          ? IbudoTheme.accent.opacity(0.08) : IbudoTheme.foreground.opacity(isOpen ? 0.05 : 0),
        in: shape
      )
      .background(SettingsStyle.cardFill, in: shape)
  }
}
