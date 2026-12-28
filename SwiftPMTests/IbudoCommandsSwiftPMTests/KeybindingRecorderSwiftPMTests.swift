import IbudoCommands
import IbudoCore
import Testing

struct KeybindingRecorderSwiftPMTests {
  @Test(arguments: [
    ("cmd-q", "macOS uses ⌘Q to quit ibùdó. Try another."),
    ("cmd-h", "macOS uses ⌘H to hide ibùdó. Try another."),
    ("cmd-m", "macOS uses ⌘M to minimize the window. Try another."),
    ("cmd-\u{F704}", "ibùdó can't use that key."),
    ("cmd-home", "ibùdó can't use that key."),
    ("a", "Add ⌘, ⌃ or ⌥, or start with ⌃."),
    ("shift-a", "Add ⌘, ⌃ or ⌥, or start with ⌃."),
  ])
  func aFirstKeyThatCannotBeAKeybindingSaysWhy(keys: String, message: String) {
    var recorder = recorder(.any)

    #expect(recorder.press(Shortcut(keys)) == .refused(message))
    #expect(recorder.leaderKeys == nil)
  }

  @Test
  func otherKindsDoNotOfferTheLeaderKey() {
    var numbered = recorder(.numbered)
    var leader = recorder(.leaderKey)

    #expect(numbered.press(Shortcut("a")) == .refused("Add ⌘, ⌃ or ⌥."))
    #expect(leader.press(Shortcut("a")) == .refused("Add ⌘, ⌃ or ⌥."))
    #expect(
      numbered.press(Shortcut("ctrl-."), digit: nil)
        == .refused("End with a number, such as ⌃1."))
    #expect(leader.press(Shortcut("ctrl-.")) == .finished(.shortcut(Shortcut("ctrl-."))))
  }

  @Test
  func aNumberedRowWantsOneOfItsNumbers() {
    var recorder = recorder(.numbered)

    #expect(
      recorder.press(Shortcut("cmd-0"), digit: 0) == .refused("End with a number, such as ⌃1."))
    #expect(
      recorder.press(Shortcut("cmd-shift-!"), digit: 1)
        == .finished(.shortcut(Shortcut("cmd-shift-!"))))
  }

  @Test(arguments: ["cmd-e", "cmd-option-h", "ctrl-option-left"])
  func keysWithAModifierFinishAtOnce(keys: String) {
    var recorder = recorder(.any)

    #expect(recorder.press(Shortcut(keys)) == .finished(.shortcut(Shortcut(keys))))
  }

  @Test
  func theLeaderKeyStartsASequenceThatReturnEndsAfterOneKey() {
    var recorder = recorder(.any)

    #expect(recorder.press(Shortcut("ctrl-.")) == .more)
    #expect(recorder.press(Shortcut("g")) == .more)
    #expect(recorder.leaderKeys == ["g"])
    #expect(recorder.press(Shortcut("return")) == finished("g"))
  }

  @Test
  func theSecondKeyFinishesASequenceAndModifiersDoNotJoinIt() {
    var recorder = recorder(.any)
    _ = recorder.press(Shortcut("ctrl-."))

    #expect(recorder.press(Shortcut("return")) == .more, "Return first is a key of the sequence")
    for keys in ["shift-g", "cmd-g", "ctrl-.", "option-g"] {
      #expect(recorder.press(Shortcut(keys)) == .refused("Press leader keys on their own."))
    }
    #expect(recorder.press(Shortcut("home")) == .refused("ibùdó can't use that key."))
    #expect(recorder.leaderKeys == ["return"])
    #expect(recorder.press(Shortcut("return")) == finished("return"))
  }

  @Test(arguments: [
    (UInt16(53), "\u{1B}", [String](), "escape"),
    (115, "\u{F729}", [], "home"),
    (116, "\u{F72C}", ["cmd", "shift"], "cmd-shift-page-up"),
    // AZERTY types & on this key.
    (18, "&", ["shift"], "shift-1"),
    // AZERTY's Q, Dvorak's quote.
    (0, "q", ["option"], "option-q"),
    (12, "'", [], "'"),
    // Cyrillic and German type no ASCII here.
    (0, "ф", ["ctrl"], "ctrl-a"),
    (27, "ß", [], "-"),
  ])
  func aSentKeyIsTheKeyThatTypesItOnThisKeyboard(
    keyCode: UInt16, typed: String, modifiers: [String], sent: String
  ) {
    let key = KeybindingRecorder.sentKey(keyCode: keyCode, typed: typed, modifiers: modifiers)

    #expect(key?.normalized == sent)
  }

  @Test(arguments: [
    // F1, and AZERTY's ), which no key on a US keyboard types alone.
    (UInt16(122), "\u{F704}"), (27, ")"),
  ])
  func aKeyATerminalCannotBeSentIsRefused(keyCode: UInt16, typed: String) {
    #expect(KeybindingRecorder.sentKey(keyCode: keyCode, typed: typed, modifiers: []) == nil)
  }

  private func recorder(_ kind: KeybindingRecorder.Kind) -> KeybindingRecorder {
    KeybindingRecorder(kind: kind, leader: Shortcut("ctrl-."))
  }

  private func finished(_ keys: String...) -> KeybindingRecorder.Outcome {
    .finished(.leaderSequence(LeaderSequence(keys: keys)))
  }
}
