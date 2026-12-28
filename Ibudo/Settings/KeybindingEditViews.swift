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
  /// A sent key only means something to a terminal.
  let sendsKey: Bool
  let select: (KeymapContext) -> Void

  private var places: [KeymapContext] {
    let offered: [KeymapContext] =
      sendsKey
      ? [.terminalPane, .sshPane]
      : [
        .workspace, .pane, .terminalPane, .sshPane, .browserPane, .filePreviewPane, .diffPane,
        .composer, .gitPanel, .fileTreePanel, .snippetsPanel,
      ]
    return offered.contains { $0.placeName == place.placeName } ? offered : offered + [place]
  }

  var body: some View {
    IbudoMenuButton(items: {
      places.map { offered in
        .action(title: offered.placeName, isSelected: offered.placeName == place.placeName) {
          select(offered)
        }
      }
    }) {
      HStack(spacing: IbudoTheme.scaled(4)) {
        Text(place.placeName).lineLimit(1).font(IbudoTheme.swiftUIFont(size: 12))
        Image(systemName: "chevron.down").font(IbudoTheme.iconFont(size: 8, weight: .semibold))
      }
      // Everywhere is the usual place, so the narrower ones stand out.
      .foregroundStyle(
        place.placeName == KeymapContext.workspace.placeName
          ? IbudoTheme.secondaryText : IbudoTheme.foreground)
    }
  }
}

/// What an open row says, and the buttons under it.
struct KeybindingStrip: View {
  let editor: KeybindingsEditor
  let open: KeybindingsEditor.Open
  var reset: KeybindingReset?

  /// The row whose own keybinding is being changed.
  private var row: KeybindingRow? {
    guard case .row(let row) = open.target else { return nil }
    return row
  }

  private var isFirstStep: Bool {
    guard case .record(let recorder) = open.step else { return false }
    return recorder.leaderKeys == nil
  }

  private var canRemove: Bool { row?.entries.isEmpty == false }
  private var canAddAnother: Bool {
    canRemove && row?.isNumbered == false && row?.actionID != "input.send_key"
  }
  private var hasRowButtons: Bool {
    isFirstStep && row != nil && (canRemove || reset != nil)
  }

  var body: some View {
    Group {
      if hasRowButtons {
        VStack(alignment: .leading, spacing: IbudoTheme.scaled(8)) {
          message
          ViewThatFits(in: .horizontal) {
            HStack(spacing: IbudoTheme.scaled(8)) {
              removeButton
              resetButton
              addAnotherButton
              Spacer(minLength: IbudoTheme.scaled(8))
              cancelButton
            }
            VStack(alignment: .leading, spacing: IbudoTheme.scaled(6)) {
              HStack(spacing: IbudoTheme.scaled(8)) {
                removeButton
                resetButton
              }
              HStack(spacing: IbudoTheme.scaled(8)) {
                addAnotherButton
                Spacer(minLength: IbudoTheme.scaled(8))
                cancelButton
              }
            }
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
    case .numbered: return "Press the new keys with any number."
    case .leaderKey: return "Press the new leader key."
    case .any: return "Press the new keys, or \(leaderKeys) first for a leader keybinding."
    }
  }

  @ViewBuilder private var removeButton: some View {
    if canRemove { button("Remove", identifier: "remove") { editor.remove() } }
  }

  @ViewBuilder private var resetButton: some View {
    if let reset, let row { button(reset.label, identifier: "reset") { editor.reset(row.id) } }
  }

  @ViewBuilder private var addAnotherButton: some View {
    if canAddAnother { button("Add Another", identifier: "addAnother") { editor.addAnother() } }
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
          SettingsHelpText(setting.help)
        }
      }
      if let open { KeybindingStrip(editor: editor, open: open) }
    }
    .padding(.vertical, IbudoTheme.scaledExtra(4))
    .onChange(of: editor.focusRequest) { _, id in
      guard id == KeybindingsEditor.leaderID else { return }
      focused = true
      editor.focusRequest = nil
    }
  }
}
