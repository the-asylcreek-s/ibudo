import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage
import SwiftUI

/// Where the keys of an open row, or the key it sends, show as they are pressed.
struct KeybindingKeysBox: View {
  let open: KeybindingsEditor.Open
  let leader: ConfiguredLeaderShortcut?

  private var sequence: [String]? {
    guard case .record(let recorder) = open.step else { return nil }
    return recorder.leaderKeys
  }

  var body: some View {
    HStack(spacing: IbudoTheme.scaled(5)) {
      if let sequence {
        CommandPaletteShortcutKeys(
          display: ShortcutDisplay(
            trigger: .leaderSequence(LeaderSequence(keys: sequence)), leader: leader))
        Text("…")
      } else if !open.held.isEmpty {
        CommandPaletteShortcutKeys(display: ShortcutDisplay(strokes: [open.held]))
      } else if let display = open.editsSentKey
        ? open.sent.map({ ShortcutDisplay(sending: $0) }) : open.pressed
      {
        CommandPaletteShortcutKeys(display: display)
      } else {
        Text(open.editsSentKey ? "Press a key" : "Press keys")
          .foregroundStyle(IbudoTheme.secondaryText).lineLimit(1).fixedSize()
      }
    }
    .padding(.horizontal, IbudoTheme.scaled(8))
    .frame(minHeight: IbudoTheme.scaled(24))
    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(IbudoTheme.accent, lineWidth: 1.5) }
    .contentShape(Rectangle())
  }
}

/// The place a keybinding works in, as a menu.
struct KeybindingPlaceMenu: View {
  let place: KeymapContext
  let places: [KeymapContext]
  let select: (KeymapContext) -> Void

  var body: some View {
    Group {
      if places.count == 1 {
        name
      } else {
        IbudoMenuButton(items: {
          places.map { offered in
            .action(title: offered.placeName, isSelected: offered.placeName == place.placeName) {
              select(offered)
            }
          }
        }) {
          HStack(spacing: IbudoTheme.scaled(4)) {
            name
            Image(systemName: "chevron.down").font(IbudoTheme.iconFont(size: 8, weight: .semibold))
          }
        }
      }
    }
    // Everywhere is the usual place, so the narrower ones stand out.
    .foregroundStyle(
      place.placeName == KeymapContext.workspace.placeName
        ? IbudoTheme.secondaryText : IbudoTheme.foreground)
  }

  private var name: some View {
    Text(place.placeName).lineLimit(1).font(IbudoTheme.swiftUIFont(size: 12))
  }
}

/// Adds a keybinding beside the ones an action has. It asks for the place first when there are several.
struct KeybindingAddButton: View {
  let action: KeybindingAction
  let leader: ConfiguredLeaderShortcut?
  let add: (KeymapContext) -> Void
  @State private var isHovered = false

  var body: some View {
    Group {
      if action.places.count == 1 {
        Button {
          add(action.places[0])
        } label: {
          icon
        }
        .buttonStyle(.plain)
      } else {
        IbudoMenuButton(items: {
          [.label("Add keys that work in")]
            + action.places.map { place in
              .action(
                title: place.placeName, trailingDetail: action.keysText(in: place, leader: leader)
              ) { add(place) }
            }
        }) {
          icon
        }
      }
    }
    .onHover { isHovered = $0 }
    .help("Add another keybinding")
    .accessibilityLabel("Add another keybinding for \(action.rows[0].title)")
    .accessibilityIdentifier("keybinding.add.\(action.id)")
  }

  private var icon: some View {
    Image(systemName: "plus")
      .font(IbudoTheme.iconFont(size: 10, weight: .medium))
      .foregroundStyle(isHovered ? IbudoTheme.foreground : IbudoTheme.tertiaryText)
      .frame(width: IbudoTheme.scaled(16), height: IbudoTheme.scaled(16))
      .contentShape(Rectangle())
  }
}

/// What a change did, under the keybinding it changed, with its Undo.
struct KeybindingNoteLine: View {
  let note: KeybindingsEditor.Note
  let undo: () -> Void

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: IbudoTheme.scaled(8)) {
      Text(note.text).fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("keybinding.note")
      if note.canUndo {
        Button(action: undo) { Text("Undo").underline().contentShape(Rectangle()) }
          .buttonStyle(.plain)
          .accessibilityLabel("Undo this change")
          .accessibilityIdentifier("keybinding.note.undo")
      }
    }
    .font(IbudoTheme.swiftUIFont(size: 12))
  }
}

/// What an open row says, and the buttons under it.
struct KeybindingStrip: View {
  let editor: KeybindingsEditor
  let open: KeybindingsEditor.Open
  var removeTitle = "Remove"

  /// The row whose own keybinding is being changed.
  private var row: KeybindingRow? {
    guard case .row(let row) = open.target else { return nil }
    return row
  }

  private var isFirstStep: Bool {
    guard case .record(let recorder) = open.step else { return false }
    return recorder.leaderKeys == nil
  }

  var body: some View {
    Group {
      if isFirstStep, let row, row.entry != nil {
        VStack(alignment: .leading, spacing: IbudoTheme.scaled(8)) {
          message
          HStack(spacing: IbudoTheme.scaled(8)) {
            button(removeTitle, identifier: "remove") { editor.remove() }
            Spacer(minLength: IbudoTheme.scaled(8))
            cancelButton
          }
        }
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: IbudoTheme.scaled(8)) {
            message.frame(
              idealWidth: IbudoTheme.scaled(240), maxWidth: .infinity, alignment: .leading)
            answerButtons.fixedSize()
          }
          VStack(alignment: .leading, spacing: IbudoTheme.scaled(6)) {
            message
            HStack(spacing: 0) {
              Spacer(minLength: 0)
              answerButtons
            }
          }
        }
      }
    }
    .font(IbudoTheme.swiftUIFont(size: 12))
  }

  private var message: some View {
    Text(text).fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityIdentifier("keybinding.message")
  }

  private var leaderKeys: String { ShortcutDisplayLabel.keys(for: editor.leaderKey).joined() }

  private var text: AttributedString {
    if case .ask(let proposal, _) = open.step, let question = proposal.taken {
      return quiet(question.text, except: question.emphasized)
    }
    guard let message = open.message else { return quiet(hint, except: [leaderKeys]) }
    var text = AttributedString(message)
    text.foregroundColor = IbudoTheme.foreground
    return text
  }

  private func quiet(_ string: String, except names: [String]) -> AttributedString {
    var text = AttributedString(string)
    text.foregroundColor = IbudoTheme.secondaryText
    for name in names {
      if let range = text.range(of: name) { text[range].foregroundColor = IbudoTheme.foreground }
    }
    return text
  }

  private var hint: String {
    if case .recordSent = open.step {
      return "Press the key the terminal should get. Any key works, even Esc."
    }
    guard case .record(let recorder) = open.step else { return "Saving…" }
    if let keys = recorder.leaderKeys {
      return keys.isEmpty ? "Now one or two more keys." : "One more key, or ↩ to finish."
    }
    switch recorder.kind {
    case .leaderKey: return "Press the new leader key."
    case .any: return "Press the new keys, or \(leaderKeys) first for a leader keybinding."
    }
  }

  private var cancelButton: some View {
    button("Cancel", identifier: "cancel") { editor.cancel(restoringFocus: true) }
  }

  private var answerButtons: some View {
    HStack(spacing: IbudoTheme.scaled(8)) {
      if case .ask = open.step {
        button("Replace", identifier: "replace") { editor.replace() }
          .buttonStyle(.borderedProminent)
      }
      cancelButton
    }
  }

  private func button(_ title: String, identifier: String, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Text(title).font(IbudoTheme.swiftUIFont(size: 12)).lineLimit(1)
    }
    .accessibilityIdentifier("keybinding.strip.\(identifier)")
  }
}

/// The leader key, recorded like a row's keys and saved in the config file.
struct KeybindingLeaderRow: View {
  let editor: KeybindingsEditor
  let configuration: AppConfigurationOwner
  @FocusState private var focused: Bool

  private let setting = ConfigurationSetting.leader
  private var open: KeybindingsEditor.Open? {
    editor.openID == KeybindingsEditor.leaderID ? editor.open : nil
  }

  private var display: ShortcutDisplay {
    ShortcutDisplay(
      strokes: [ShortcutDisplayLabel.keys(for: editor.leaderKey)], isLeaderSequence: true)
  }

  private var help: String {
    "Starts a leader keybinding, such as \(display.keysText) then f."
  }

  var body: some View {
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(8)) {
      LabeledContent {
        Button {
          editor.recordLeader()
        } label: {
          if let open {
            KeybindingKeysBox(open: open, leader: nil)
          } else {
            CommandPaletteShortcutKeys(display: display).contentShape(Rectangle())
          }
        }
        .buttonStyle(.plain)
        .focused($focused)
        .accessibilityLabel("Change the leader key, now \(display.spokenText)")
        .accessibilityIdentifier(setting.rawValue)
      } label: {
        VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
          HStack(spacing: IbudoTheme.scaled(4)) {
            Text(setting.label)
            if configuration.isChanged(setting) {
              SettingsResetButton(setting: setting) { editor.saveLeader(nil) }
            }
          }
          if open == nil { SettingsHelpText(help) }
        }
      }
      if let open {
        KeybindingStrip(editor: editor, open: open)
      } else if let note = editor.note, note.rowID == KeybindingsEditor.leaderID {
        KeybindingNoteLine(note: note) { editor.undo() }
      }
    }
    .padding(.vertical, IbudoTheme.scaledExtra(4))
    .onChange(of: editor.focusRequest) { _, id in
      guard id == KeybindingsEditor.leaderID else { return }
      focused = true
      editor.focusRequest = nil
    }
  }
}
