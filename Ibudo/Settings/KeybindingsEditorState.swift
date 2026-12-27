import IbudoCommands
import IbudoCore
import IbudoStorage

extension KeybindingsEditor {
  struct Open {
    enum Target {
      case row(KeybindingRow)
      /// Another keybinding beside the row's own.
      case draft(KeybindingRow)
      /// A new keybinding that sends a key to a terminal.
      case newSend
      case leader

      var numberedRow: KeybindingRow? {
        switch self {
        case .row(let row), .draft(let row): row.isNumbered ? row : nil
        case .newSend, .leader: nil
        }
      }
    }

    enum Step {
      case record(KeybindingRecorder)
      /// The next press is the key a terminal gets.
      case recordSent
      /// The keys are nil when none were pressed: for another place or sent key, or a reset.
      case ask(KeybindingProposal, KeybindingKeys?)
      case saving
    }

    let target: Target
    var place: KeymapContext
    var step: Step
    /// A refusal, or why a save failed.
    var message: String?
    /// The modifiers held down before a key.
    var held: [String] = []
    /// The finished keys, while they are asked about or saved.
    var pressed: ShortcutDisplay?
    /// The key to send instead of the row's, or for a new keybinding.
    var sent: InputKeyStroke?

    var id: String {
      switch target {
      case .row(let row): row.id
      case .draft(let row): "draft|\(row.id)"
      case .newSend: KeybindingsEditor.newSendID
      case .leader: KeybindingsEditor.leaderID
      }
    }

    /// What VoiceOver calls the keybinding.
    var name: String {
      switch target {
      case .row(let row), .draft(let row): row.spokenTitle
      case .newSend:
        sent.map { "Send \(ShortcutDisplay(sending: $0).spokenText)" } ?? "Send a key"
      case .leader: "the leader key"
      }
    }

    /// Whether the key to send is what is being changed, rather than the keys to press.
    var editsSentKey: Bool {
      if case .recordSent = step { return true }
      guard case .row = target else { return false }
      return sent != nil && pressed == nil
    }
  }

  struct Note {
    enum Undo {
      case keymap(KeymapSave)
      case leader(old: String?, saved: Shortcut)
    }

    let text: String
    var undo: Undo?
  }
}
