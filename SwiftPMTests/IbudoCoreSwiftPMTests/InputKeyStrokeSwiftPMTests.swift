import IbudoCore
import Testing

@Suite("InputKeyStroke")
struct InputKeyStrokeSwiftPMTests {
  @Test
  func normalizesDestinationKeyChords() {
    #expect(InputKeyStroke("CTRL-L") == InputKeyStroke("ctrl-l"))
    #expect(InputKeyStroke("control-l")?.normalized == "ctrl-l")
    #expect(InputKeyStroke("cmd-shift-p")?.normalized == "cmd-shift-p")
    #expect(InputKeyStroke("command-shift-p")?.normalized == "cmd-shift-p")
    #expect(InputKeyStroke("alt-control-delete")?.normalized == "ctrl-option-delete")
    #expect(InputKeyStroke("option-command-shift-return")?.normalized == "cmd-option-shift-return")
  }

  @Test
  func acceptsDocumentedNamedKeys() {
    #expect(InputKeyStroke("left")?.normalized == "left")
    #expect(InputKeyStroke("right")?.normalized == "right")
    #expect(InputKeyStroke("up")?.normalized == "up")
    #expect(InputKeyStroke("down")?.normalized == "down")
    #expect(InputKeyStroke("esc")?.normalized == "escape")
    #expect(InputKeyStroke("escape")?.normalized == "escape")
    #expect(InputKeyStroke("return")?.normalized == "return")
    #expect(InputKeyStroke("enter")?.normalized == "return")
    #expect(InputKeyStroke("tab")?.normalized == "tab")
    #expect(InputKeyStroke("backspace")?.normalized == "backspace")
    #expect(InputKeyStroke("delete")?.normalized == "delete")
    #expect(InputKeyStroke("space")?.normalized == "space")
    #expect(InputKeyStroke("home")?.normalized == "home")
    #expect(InputKeyStroke("end")?.normalized == "end")
    #expect(InputKeyStroke("page-up")?.normalized == "page-up")
    #expect(InputKeyStroke("page-down")?.normalized == "page-down")
  }

  @Test
  func acceptsPrintableBaseKeys() {
    #expect(InputKeyStroke("a")?.normalized == "a")
    #expect(InputKeyStroke("A")?.normalized == "a")
    #expect(InputKeyStroke("1")?.normalized == "1")
    #expect(InputKeyStroke("-")?.normalized == "-")
    #expect(InputKeyStroke("ctrl--")?.normalized == "ctrl--")
  }

  @Test
  func rejectsInvalidDestinationKeyChords() {
    for rawValue in [
      "",
      " ",
      "ctrl-ctrl-l",
      "ctrl-control-l",
      "ctrl-pageup",
      "pageup",
      "ctrl-",
      "-ctrl",
      "ctrl--l",
      "ctrl-l up",
      "ctrl-l,up",
      "ctrl+l",
      "ctrl-l-up",
    ] {
      #expect(InputKeyStroke(rawValue) == nil)
    }
  }
}
