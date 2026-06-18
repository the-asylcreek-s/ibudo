import IbudoCore
import XCTest

@testable import IbudoStorage

final class IbudoKeymapLoaderTests: XCTestCase {
  func testLoadsDefaultKeymapWhenFileIsMissing() {
    let result = IbudoKeymapLoader().loadKeymap(
      from: URL(fileURLWithPath: "/tmp/missing-\(UUID().uuidString).jsonc"))

    XCTAssertEqual(result.keymap.bindings.count, IbudoKeymap.defaults.bindings.count)
    XCTAssertEqual(result.state, .defaulted)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testLoadsTemplateKeymap() throws {
    let url = try writeKeymap(ConfigurationTemplateWriter.keymapTemplate)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertTrue(
      result.keymap.bindings.contains {
        $0.context == .workspace && $0.shortcut.normalized == "cmd-p"
          && $0.value.actionID == ActionID("command_palette.open")
      })
  }

  func testJsonCommentsAreAllowed() throws {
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

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.keymap.bindings.count, 1)
  }

  func testUnterminatedJsonBlockCommentRejectsKeymap() throws {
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

    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.keymap, .defaults)
    XCTAssertEqual(result.diagnostics.first?.severity, .error)
  }

  func testUnknownGroupFieldsAreIgnored() throws {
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

    XCTAssertEqual(result.state, .loaded)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testUnknownContextRejectsKeymap() throws {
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

    XCTAssertEqual(result.keymap, .defaults)
    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.diagnostics.first?.domain, .keymap)
    XCTAssertEqual(result.diagnostics.first?.location, "Editor")
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
  }

  func testNullBindingDisablesShortcut() throws {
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

    XCTAssertEqual(result.keymap.bindings.first?.value, .disabled)
  }

  func testParameterizedBindingParsesPayload() throws {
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

    XCTAssertEqual(result.keymap.bindings.first?.value.actionID, ActionID("git.discard_selected"))
    XCTAssertEqual(result.keymap.bindings.first?.value.payload["target"], .string("selection"))
    XCTAssertEqual(result.keymap.bindings.first?.value.payload["force"], .bool(false))
  }

  func testParameterizedBindingParsesZeroAndOnePayloadsAsNumbers() throws {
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

    XCTAssertEqual(result.state, .loaded)
    XCTAssertTrue(result.diagnostics.isEmpty)
    XCTAssertEqual(result.keymap.bindings[0].value.payload["index"], .number(1))
    XCTAssertEqual(result.keymap.bindings[1].value.payload["index"], .number(0))
    XCTAssertEqual(result.keymap.bindings[2].value.payload["enabled"], .bool(false))
  }

  func testEscapedActionIDUsesJSONStringDecoding() throws {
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

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.keymap.bindings.first?.value.actionID, ActionID("git.show/status\r"))
  }

  func testEscapedPayloadStringUsesJSONStringDecoding() throws {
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

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(
      result.keymap.bindings.first?.value.payload["target"],
      .string("line\rfeed\u{08}form\u{0C}slash/unicode!"))
  }

  func testSameContextDuplicateShortcutKeepsLaterBindingAndWarns() throws {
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

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.keymap.bindings.count, 1)
    XCTAssertEqual(result.keymap.bindings.first?.value.actionID, ActionID("settings.open"))
    XCTAssertEqual(result.diagnostics.first?.severity, .warning)
  }

  func testExactDuplicateShortcutKeepsLaterBindingAndWarns() throws {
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

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.keymap.bindings.count, 1)
    XCTAssertEqual(result.keymap.bindings.first?.value.actionID, ActionID("settings.open"))
    XCTAssertEqual(result.diagnostics.first?.severity, .warning)
  }

  func testAliasAndModifierOrderDuplicateShortcutKeepsLaterBindingAndWarns() throws {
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

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.keymap.bindings.count, 1)
    XCTAssertEqual(result.keymap.bindings.first?.shortcut.normalized, "cmd-shift-p")
    XCTAssertEqual(result.keymap.bindings.first?.value.actionID, ActionID("settings.open"))
    XCTAssertEqual(result.diagnostics.first?.severity, .warning)
  }

  func testEmptyShortcutComponentsRejectKeymap() throws {
    let url = try writeKeymap(
      """
      [
        { "context": "Workspace", "bindings": { "cmd--p": "command_palette.open" } }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.diagnostics.first?.location, "cmd--p")
  }

  func testSameShortcutAcrossContextsDoesNotWarn() throws {
    let url = try writeKeymap(
      """
      [
        { "context": "Workspace", "bindings": { "cmd-p": "command_palette.open" } },
        { "context": "TerminalPane", "bindings": { "cmd-p": "pane.focus" } }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testInvalidShortcutRejectsKeymap() throws {
    let url = try writeKeymap(
      """
      [
        { "context": "Workspace", "bindings": { "cmd": "command_palette.open" } }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.diagnostics.first?.location, "cmd")
  }

  func testWhitespaceShortcutKeyRejectsKeymap() throws {
    let url = try writeKeymap(
      """
      [
        { "context": "Workspace", "bindings": { "cmd- ": "command_palette.open" } }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.diagnostics.first?.location, "cmd- ")
  }

  func testEscapedNewlineShortcutKeyRejectsKeymap() throws {
    let url = try writeKeymap(
      """
      [
        { "context": "Workspace", "bindings": { "cmd-\\n": "command_palette.open" } }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    XCTAssertEqual(result.state, .defaulted)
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
