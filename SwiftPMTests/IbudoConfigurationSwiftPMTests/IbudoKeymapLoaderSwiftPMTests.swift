import Foundation
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("IbudoKeymapLoader")
struct IbudoKeymapLoaderSwiftPMTests {
  @Test
  func loadsDefaultKeymapWhenFileIsMissing() {
    let result = IbudoKeymapLoader().loadKeymap(
      from: URL(fileURLWithPath: "/tmp/missing-\(UUID().uuidString).jsonc"))

    #expect(result.keymap.bindings.count == IbudoKeymap.defaults.bindings.count)
    #expect(result.state == .defaulted)
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func loadsTemplateKeymap() throws {
    let url = try writeKeymap(ConfigurationTemplateWriter.keymapTemplate)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(
      result.keymap.bindings.contains {
        $0.context == .workspace && $0.shortcut.normalized == "cmd-p"
          && $0.value.actionID == ActionID("command_palette.open")
      })
  }

  @Test
  func jsonCommentsAreAllowed() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            // Opens palette
            "cmd-p": "command_palette.open"
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.keymap.bindings.count == 1)
  }

  @Test
  func unterminatedJsonBlockCommentRejectsKeymap() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            "cmd-p": "command_palette.open"
          }
        }
      ]
      /*
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .defaulted)
    #expect(result.keymap == .defaults)
    #expect(result.diagnostics.first?.severity == .error)
  }

  @Test
  func unknownGroupFieldsAreIgnored() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "ignored": true,
          "bindings": {
            "cmd-p": "command_palette.open"
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func unknownContextRejectsKeymap() throws {
    let source = """
      [
        {
          "context": "Editor",
          "bindings": {
            "cmd-p": "command_palette.open"
          }
        }
      ]
      """
    let url = try writeKeymap(source)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.keymap == .defaults)
    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.domain == .keymap)
    #expect(result.diagnostics.first?.location == "Editor")
    #expect(try String(contentsOf: url, encoding: .utf8) == source)
  }

  @Test
  func nullBindingDisablesShortcut() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            "cmd-p": null
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.keymap.bindings.first?.value == .disabled)
  }

  @Test
  func parameterizedBindingParsesPayload() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "GitPanel",
          "bindings": {
            "backspace": ["git.discard_selected", { "target": "selection", "force": false }]
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.keymap.bindings.first?.value.actionID == ActionID("git.discard_selected"))
    #expect(result.keymap.bindings.first?.value.payload["target"] == .string("selection"))
    #expect(result.keymap.bindings.first?.value.payload["force"] == .bool(false))
  }

  @Test
  func parameterizedBindingParsesZeroAndOnePayloadsAsNumbers() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            "cmd-1": ["workspace_tab.goto", { "index": 1 }],
            "cmd-0": ["workspace_tab.goto", { "index": 0 }],
            "cmd-b": ["test.boolean", { "enabled": false }]
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.diagnostics.isEmpty)
    #expect(result.keymap.bindings[0].value.payload["index"] == .number(1))
    #expect(result.keymap.bindings[1].value.payload["index"] == .number(0))
    #expect(result.keymap.bindings[2].value.payload["enabled"] == .bool(false))
  }

  @Test
  func escapedActionIDUsesJSONStringDecoding() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            "cmd-g": "\\u0067it.show\\/status\\r"
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.keymap.bindings.first?.value.actionID == ActionID("git.show/status\r"))
  }

  @Test
  func escapedPayloadStringUsesJSONStringDecoding() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "GitPanel",
          "bindings": {
            "backspace": ["git.discard_selected", { "target": "line\\rfeed\\bform\\fslash\\/unicode\\u0021" }]
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(
      result.keymap.bindings.first?.value.payload["target"]
        == .string("line\rfeed\u{08}form\u{0C}slash/unicode!"))
  }

  @Test
  func sameContextDuplicateShortcutKeepsLaterBindingAndWarns() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            "cmd-p": "command_palette.open",
            "cmd-P": "settings.open"
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.keymap.bindings.count == 1)
    #expect(result.keymap.bindings.first?.value.actionID == ActionID("settings.open"))
    #expect(result.diagnostics.first?.severity == .warning)
  }

  @Test
  func exactDuplicateShortcutKeepsLaterBindingAndWarns() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            "cmd-p": "command_palette.open",
            "cmd-p": "settings.open"
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.keymap.bindings.count == 1)
    #expect(result.keymap.bindings.first?.value.actionID == ActionID("settings.open"))
    #expect(result.diagnostics.first?.severity == .warning)
  }

  @Test
  func aliasAndModifierOrderDuplicateShortcutKeepsLaterBindingAndWarns() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            "cmd-shift-p": "command_palette.open",
            "shift-command-p": "settings.open"
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.keymap.bindings.count == 1)
    #expect(result.keymap.bindings.first?.shortcut.normalized == "cmd-shift-p")
    #expect(result.keymap.bindings.first?.value.actionID == ActionID("settings.open"))
    #expect(result.diagnostics.first?.severity == .warning)
  }

  @Test
  func emptyShortcutComponentsRejectKeymap() throws {
    let url = try writeKeymap(
      """
      [
        { "context": "Workspace", "bindings": { "cmd--p": "command_palette.open" } }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.location == "cmd--p")
  }

  @Test
  func sameShortcutAcrossContextsDoesNotWarn() throws {
    let url = try writeKeymap(
      """
      [
        { "context": "Workspace", "bindings": { "cmd-p": "command_palette.open" } },
        { "context": "TerminalPane", "bindings": { "cmd-p": "pane.focus" } }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.diagnostics.isEmpty)
  }

  @Test
  func invalidShortcutRejectsKeymap() throws {
    let url = try writeKeymap(
      """
      [
        { "context": "Workspace", "bindings": { "cmd": "command_palette.open" } }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.location == "cmd")
  }

  @Test
  func whitespaceShortcutKeyRejectsKeymap() throws {
    let url = try writeKeymap(
      """
      [
        { "context": "Workspace", "bindings": { "cmd- ": "command_palette.open" } }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.location == "cmd- ")
  }

  @Test
  func escapedNewlineShortcutKeyRejectsKeymap() throws {
    let url = try writeKeymap(
      """
      [
        { "context": "Workspace", "bindings": { "cmd-\\n": "command_palette.open" } }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .defaulted)
  }

  private func writeKeymap(_ source: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-keymap-loader-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("keymap.jsonc")
    try source.write(to: url, atomically: true, encoding: .utf8)
    return url
  }
}
