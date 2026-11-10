import Foundation
import IbudoCore
@testable import IbudoStorage
import Testing

@Suite("IbudoKeymapLoader")
struct IbudoKeymapLoaderSwiftPMTests {
  @Test
  func wrapperPreservesArrayOrderingDuplicateResolutionAndLeaderBindings() throws {
    let groups = """
      [
        { "context": "Workspace", "bindings": {
          "cmd-p": "command_palette.open",
          "cmd-t": null,
          "cmd-p": "settings.open",
          "<leader> w c": "workspace_tab.create"
        } },
        { "context": "Workspace", "bindings": {
          "cmd-p": ["pane.rename", {"title":"Work"}]
        } }
      ]
      """
    let wrapped = """
      {
        // Editor metadata must not interfere with ordered keymap parsing.
        "extra": {"keymap": [{"unrelated": true}]},
        "keymap": \(groups),
        "$schema": "https://example.invalid/keymap.schema.json"
      }
      """
    let legacy = IbudoKeymapLoader().loadKeymap(from: try writeKeymap(groups))
    let url = try writeKeymap(wrapped)
    let result = IbudoKeymapLoader().loadKeymap(from: url)
    #expect(result.state == .loaded)
    #expect(result.keymap == legacy.keymap)
    #expect(result.diagnostics.map(\.summary) == legacy.diagnostics.map(\.summary))
    #expect(result.diagnostics.count == 2)
    #expect(result.keymap.bindings.last?.value.actionID == "pane.rename")
    #expect(try String(contentsOf: url, encoding: .utf8) == wrapped)
  }

  @Test(arguments: ["{\"keymap\":[]}", "{\"$schema\":\"./schema.json\",\"keymap\":[]}"])
  func wrappedEmptyMapDoesNotRestoreDefaults(_ source: String) throws {
    let result = IbudoKeymapLoader().loadKeymap(from: try writeKeymap(source))
    #expect(result.state == .loaded)
    #expect(result.keymap.bindingEntries.isEmpty)
    #expect(result.diagnostics.isEmpty)
  }

  @Test(arguments: [
    "{}", "{\"$schema\":\"./schema.json\"}", "{\"keymap\":{}}",
    "{\"keymap\":[1]}", "{\"keymap\":null}", "{\"$schema\":42,\"keymap\":[]}",
    "{\"$schema\":null,\"keymap\":[]}",
  ])
  func malformedWrapperIsRejected(_ source: String) throws {
    let result = IbudoKeymapLoader().loadKeymap(from: try writeKeymap(source))
    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.severity == .error)
  }

  @Test
  func defaultNewTerminalPaneShortcutIsAvailableAcrossWorkspaceTabPanes() throws {
    let binding = try #require(
      IbudoKeymap.defaults.bindings.first {
        $0.context == .workspaceTab && $0.shortcut.normalized == "cmd-shift-t"
      })

    #expect(binding.value.actionID == "terminal.new_pane")
    #expect(binding.value.payload.isEmpty)
  }

  @Test
  func defaultBrowserBindingsAreExactAndDoNotClaimCopy() {
    let browserBindings = IbudoKeymap.defaults.bindings.filter { $0.context == .browserPane }

    #expect(browserBindings.count == 4)
    #expect(
      Dictionary(
        uniqueKeysWithValues: browserBindings.map {
          ($0.shortcut.normalized, $0.value.actionID?.rawValue)
        }) == [
          "cmd-[": "browser.back",
          "cmd-]": "browser.forward",
          "cmd-r": "browser.reload",
          "cmd-l": "browser.focus_address_bar",
        ])
    #expect(browserBindings.allSatisfy { $0.shortcut.normalized != "cmd-c" })
  }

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
  func mixedRegularAndLeaderBindingsPreserveOrderAndValues() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            "cmd-p": "command_palette.open",
            "<leader> g": "git.open",
            "<leader> return x": ["workspace_tab.goto", { "index": 2 }],
            "<leader> space": null
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.diagnostics.isEmpty)
    #expect(result.keymap.bindings.map(\.shortcut.normalized) == ["cmd-p"])
    #expect(
      result.keymap.leaderBindings.map(\.sequence.keys) == [
        ["g"],
        [ShortcutKeyName.returnKey, "x"],
        [ShortcutKeyName.space],
      ])
    #expect(
      result.keymap.bindingEntries.map(\.value.actionID) == [
        ActionID("command_palette.open"),
        ActionID("git.open"),
        ActionID("workspace_tab.goto"),
        nil,
      ])
    #expect(result.keymap.bindingEntries[2].value.payload["index"] == .number(2))
    #expect(result.keymap.bindingEntries[3].value == .disabled)
  }

  @Test
  func duplicateLeaderBindingKeepsLaterBindingAndWarns() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            "<leader> enter": "command_palette.open",
            "<leader> return": "settings.open"
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.keymap.bindings.isEmpty)
    #expect(result.keymap.leaderBindings.count == 1)
    #expect(result.keymap.leaderBindings.first?.sequence.keys == [ShortcutKeyName.returnKey])
    #expect(result.keymap.leaderBindings.first?.value.actionID == ActionID("settings.open"))
    #expect(result.diagnostics.first?.severity == .warning)
  }

  @Test
  func regularAndLeaderBindingsRemainDistinctInSameContext() throws {
    let url = try writeKeymap(
      """
      [
        {
          "context": "Workspace",
          "bindings": {
            "cmd-g": "command_palette.open",
            "<leader> g": "settings.open"
          }
        }
      ]
      """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .loaded)
    #expect(result.diagnostics.isEmpty)
    #expect(result.keymap.bindings.count == 1)
    #expect(result.keymap.leaderBindings.count == 1)
    #expect(result.keymap.bindingEntries.count == 2)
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

  @Test(arguments: invalidKeymapCases)
  func invalidKeymapIsRejected(testCase: InvalidKeymapCase) throws {
    let url = try writeKeymap(testCase.source)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    #expect(result.state == .defaulted)
    if testCase.expectsDefaultKeymap {
      #expect(result.keymap == .defaults)
    }
    if let expectedDomain = testCase.expectedDomain {
      #expect(result.diagnostics.first?.domain == expectedDomain)
    }
    if let expectedLocation = testCase.expectedLocation {
      #expect(result.diagnostics.first?.location == expectedLocation)
    }
    if let expectedSeverity = testCase.expectedSeverity {
      #expect(result.diagnostics.first?.severity == expectedSeverity)
    }
    if testCase.preservesSource {
      #expect(try String(contentsOf: url, encoding: .utf8) == testCase.source)
    }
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

struct InvalidKeymapCase: Sendable, CustomStringConvertible {
  let name: String
  let source: String
  let expectedDomain: DiagnosticDomain?
  let expectedLocation: String?
  let expectedSeverity: DiagnosticSeverity?
  let expectsDefaultKeymap: Bool
  let preservesSource: Bool

  var description: String { name }
}

private let invalidKeymapCases =
  [
    InvalidKeymapCase(
      name: "unterminated JSON block comment",
      source: """
        [
          {
            "context": "Workspace",
            "bindings": {
              "cmd-p": "command_palette.open"
            }
          }
        ]
        /*
        """,
      expectedDomain: nil,
      expectedLocation: nil,
      expectedSeverity: .error,
      expectsDefaultKeymap: true,
      preservesSource: false
    ),
    InvalidKeymapCase(
      name: "unknown context",
      source: """
        [
          {
            "context": "Editor",
            "bindings": {
              "cmd-p": "command_palette.open"
            }
          }
        ]
        """,
      expectedDomain: .keymap,
      expectedLocation: "Editor",
      expectedSeverity: nil,
      expectsDefaultKeymap: true,
      preservesSource: true
    ),
    InvalidKeymapCase(
      name: "empty shortcut component",
      source: """
        [
          { "context": "Workspace", "bindings": { "cmd--p": "command_palette.open" } }
        ]
        """,
      expectedDomain: nil,
      expectedLocation: "cmd--p",
      expectedSeverity: nil,
      expectsDefaultKeymap: false,
      preservesSource: false
    ),
    InvalidKeymapCase(
      name: "modifier-only shortcut",
      source: """
        [
          { "context": "Workspace", "bindings": { "cmd": "command_palette.open" } }
        ]
        """,
      expectedDomain: nil,
      expectedLocation: "cmd",
      expectedSeverity: nil,
      expectsDefaultKeymap: false,
      preservesSource: false
    ),
    InvalidKeymapCase(
      name: "whitespace shortcut key",
      source: """
        [
          { "context": "Workspace", "bindings": { "cmd- ": "command_palette.open" } }
        ]
        """,
      expectedDomain: nil,
      expectedLocation: "cmd- ",
      expectedSeverity: nil,
      expectsDefaultKeymap: false,
      preservesSource: false
    ),
    InvalidKeymapCase(
      name: "escaped newline shortcut key",
      source: """
        [
          { "context": "Workspace", "bindings": { "cmd-\\n": "command_palette.open" } }
        ]
        """,
      expectedDomain: nil,
      expectedLocation: nil,
      expectedSeverity: nil,
      expectsDefaultKeymap: false,
      preservesSource: false
    ),
  ]
  + invalidLeaderKeys.map { rawKey in
    InvalidKeymapCase(
      name: "invalid leader key: \(rawKey)",
      source: """
        [
          { "context": "Workspace", "bindings": { "\(rawKey)": "command_palette.open" } }
        ]
        """,
      expectedDomain: nil,
      expectedLocation: rawKey,
      expectedSeverity: nil,
      expectsDefaultKeymap: false,
      preservesSource: false
    )
  }

private let invalidLeaderKeys = [
  "<leader>",
  "<leader>   ",
  "<leader> g x y",
  "g <leader>",
  "g h",
  "<Leader> g",
  "<leader> cmd-c",
  "<leader> command-c",
  "<leader> ctrl-x",
  "<leader> shift-a",
  "<leader> escape",
]
