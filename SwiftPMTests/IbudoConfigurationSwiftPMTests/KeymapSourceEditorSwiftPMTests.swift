import Foundation
import IbudoCore
import Testing

@testable import IbudoStorage

/// The two shapes a keymap file can have. Bodies are the groups, written for the bare list.
enum KeymapFileShape: CaseIterable {
  case list
  case document

  func wrap(_ body: String) -> String {
    switch self {
    case .list: "// mine\n[\n\(body)\n]\n"
    case .document:
      "{\n  \"$schema\": \"./keymap.schema.json\",\n  \"keymap\": [\n"
        + body.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }
        .joined(separator: "\n") + "\n  ] // end\n}\n"
    }
  }
}

private func withFile(_ source: String?, body: (URL) throws -> Void) throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appendingPathComponent("keymap.jsonc")
  if let source { try Data(source.utf8).write(to: url) }
  try body(url)
}

private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

private func binding(
  _ keys: String, _ action: String?, in context: KeymapContext = .pane, index: Int? = nil
) -> KeymapBindingEntry {
  let value: KeymapBindingValue =
    action.map {
      .action(ActionID($0), payload: index.map { ["index": .number(Double($0))] } ?? [:])
    }
    ?? .disabled
  if keys.hasPrefix("<leader> ") {
    let sequence = LeaderSequence(keys: keys.split(separator: " ").dropFirst().map(String.init))
    return .leader(LeaderKeymapBinding(context: context, sequence: sequence, value: value))
  }
  return .regular(KeymapBinding(context: context, shortcut: Shortcut(keys), value: value))
}

/// Applies `edit` and compares the whole file, then checks that undo gives back the exact bytes.
@discardableResult
private func expect(
  _ edit: KeymapEdit, turns source: String, into expected: String,
  sourceLocation: SourceLocation = #_sourceLocation
) throws -> [KeymapBindingEntry] {
  var returned: [KeymapBindingEntry] = []
  try withFile(source) { url in
    let editor = KeymapSourceEditor()
    let save = try editor.apply(edit, at: url)
    try #expect(text(url) == expected, sourceLocation: sourceLocation)
    try editor.undo(save)
    try #expect(text(url) == source, sourceLocation: sourceLocation)
    returned = save.returnedDefaults
  }
  return returned
}

private func paneGroup(_ lines: String) -> String { group("Pane", lines) }

private func group(_ context: String, _ lines: String) -> String {
  "  {\n    \"context\": \"\(context)\",\n    \"bindings\": {\n\(lines)\n    }\n  },"
}

@Suite("Keymap source editing")
struct KeymapSourceEditorSwiftPMTests {
  @Test(arguments: KeymapFileShape.allCases)
  func newKeysRewriteTheKeyWhereItIs(shape: KeymapFileShape) throws {
    let lines = """
            // splits
            "command-y" /* keys */ : "pane.split_right", // right
            "cmd-u"   :   "pane.split_down", /* down */
      """
    try expect(
      KeymapEdit(
        removing: [binding("cmd-y", "pane.split_right")],
        adding: [binding("cmd-j", "pane.split_right")]),
      turns: shape.wrap(paneGroup(lines)),
      into: shape.wrap(paneGroup(lines.replacingOccurrences(of: "command-y", with: "cmd-j"))))
  }

  @Test(arguments: KeymapFileShape.allCases)
  func newKeysForADefaultAppendALineAndANull(shape: KeymapFileShape) throws {
    let before = paneGroup("      \"cmd-u\": \"pane.split_down\" // down")
    let after = paneGroup(
      """
            "cmd-u": "pane.split_down", // down
            "cmd-j": "pane.split_right",
            "cmd-d": null
      """)
    try expect(
      KeymapEdit(
        removing: [binding("cmd-d", "pane.split_right")],
        adding: [binding("cmd-j", "pane.split_right")]),
      turns: shape.wrap(before), into: shape.wrap(after))
  }

  @Test(arguments: KeymapFileShape.allCases)
  func movingALineLeavesItsCommentsBehind(shape: KeymapFileShape) throws {
    let before = paneGroup(
      "      \"cmd-y\": \"pane.close\", // close\n      \"cmd-u\": \"pane.split_down\",")
    let after =
      paneGroup("      // close\n      \"cmd-u\": \"pane.split_down\",") + "\n"
        + """
          {
            "context": "BrowserPane",
            "bindings": {
              "cmd-y": "pane.close"
            }
          },
        """
    try expect(
      KeymapEdit(
        removing: [binding("cmd-y", "pane.close")],
        adding: [binding("cmd-y", "pane.close", in: .browserPane)]),
      turns: shape.wrap(before), into: shape.wrap(after))
  }

  @Test(arguments: KeymapFileShape.allCases)
  func movingADefaultAlsoStopsItsOldKeys(shape: KeymapFileShape) throws {
    let before = group("BrowserPane", "      // browser\n      \"cmd-y\": \"browser.back\"")
    let after =
      group(
        "BrowserPane",
        "      // browser\n      \"cmd-y\": \"browser.back\",\n      \"cmd-w\": \"pane.close\"")
      + "\n" + paneGroup("      \"cmd-w\": null").dropLast()
    try expect(
      KeymapEdit(
        removing: [binding("cmd-w", "pane.close")],
        adding: [binding("cmd-w", "pane.close", in: .browserPane)]),
      turns: shape.wrap(String(before.dropLast())), into: shape.wrap(String(after)))
  }

  @Test(arguments: KeymapFileShape.allCases)
  func replacingRemovesTheOtherLine(shape: KeymapFileShape) throws {
    let before = paneGroup(
      """
            "cmd-y": "pane.split_right", // mine
            "cmd-u": "pane.split_down", // other
      """)
    let after = paneGroup("      \"cmd-u\": \"pane.split_right\", // mine\n      // other")
    try expect(
      KeymapEdit(
        removing: [binding("cmd-y", "pane.split_right"), binding("cmd-u", "pane.split_down")],
        adding: [binding("cmd-u", "pane.split_right")]),
      turns: shape.wrap(before), into: shape.wrap(after))
  }

  @Test(arguments: KeymapFileShape.allCases)
  func replacingADefaultNeedsNoNull(shape: KeymapFileShape) throws {
    let before = paneGroup("      \"cmd-y\": \"pane.split_right\", // mine")
    try expect(
      KeymapEdit(
        removing: [binding("cmd-y", "pane.split_right"), binding("cmd-w", "pane.close")],
        adding: [binding("cmd-w", "pane.split_right")]),
      turns: shape.wrap(before),
      into: shape.wrap(before.replacingOccurrences(of: "cmd-y", with: "cmd-w")))
  }

  @Test(arguments: KeymapFileShape.allCases)
  func removingYoursBringsTheDefaultBack(shape: KeymapFileShape) throws {
    let returned = try expect(
      KeymapEdit(removing: [binding("cmd-r", "browser.back", in: .browserPane)]),
      turns: shape.wrap(group("BrowserPane", "      \"cmd-r\": \"browser.back\", // was reload")),
      into: shape.wrap(group("BrowserPane", "      // was reload")))
    #expect(returned == [binding("cmd-r", "browser.reload", in: .browserPane)])
  }

  @Test(arguments: KeymapFileShape.allCases)
  func removingWhatADefaultAlsoDoesStopsTheKeys(shape: KeymapFileShape) throws {
    let before = group("Workspace", "      \"cmd-w\": \"pane.close\", // everywhere")
    let after =
      group("Workspace", "      // everywhere") + "\n" + paneGroup("      \"cmd-w\": null")
    let returned = try expect(
      KeymapEdit(removing: [binding("cmd-w", "pane.close", in: .workspace)]),
      turns: shape.wrap(before), into: shape.wrap(after))
    #expect(returned.isEmpty)
  }

  @Test(arguments: KeymapFileShape.allCases)
  func removingADefaultWritesNull(shape: KeymapFileShape) throws {
    let edit = KeymapEdit(removing: [binding("cmd-w", "pane.close")])
    try expect(
      edit,
      turns: shape.wrap(paneGroup("      \"cmd-y\": \"pane.close\",")),
      into: shape.wrap(paneGroup("      \"cmd-y\": \"pane.close\",\n      \"cmd-w\": null,")))
    try expect(
      edit,
      turns: shape.wrap(paneGroup("      \"cmd-w\": \"pane.close\", // spelled out")),
      into: shape.wrap(paneGroup("      \"cmd-w\": null, // spelled out")))
  }

  @Test(arguments: KeymapFileShape.allCases)
  func resetRemovesLinesAndWritesNoCopy(shape: KeymapFileShape) throws {
    let before = paneGroup(
      """
            "cmd-d": null, // moved
            "cmd-j": "pane.split_right", /* here */
            "cmd-u": "pane.split_down"
      """)
    let after = paneGroup("      // moved\n      /* here */\n      \"cmd-u\": \"pane.split_down\"")
    let returned = try expect(
      KeymapEdit(
        removing: [binding("cmd-j", "pane.split_right")],
        adding: [binding("cmd-d", "pane.split_right")]),
      turns: shape.wrap(before), into: shape.wrap(after))
    #expect(returned.isEmpty)
  }

  @Test func aNumberRowChangesNineBindingsInOneSave() throws {
    func row(_ modifier: String, context: KeymapContext) -> [KeymapBindingEntry] {
      (1...9).map { (number: Int) in
        binding("\(modifier)-\(number)", "pane.focus_in_slot", in: context, index: number)
      }
    }
    let added = (1...9).map {
      "      \"option-\($0)\": [\"pane.focus_in_slot\", { \"index\": \($0) }]"
    }
    let nulls = (1...9).map { "      \"ctrl-\($0)\": null" }
    let after =
      "[\n  {\n    \"context\": \"Workspace\",\n    \"bindings\": {\n"
      + (added + nulls).joined(separator: ",\n") + "\n    }\n  }\n]\n"
    try expect(
      KeymapEdit(
        removing: row("ctrl", context: .workspaceTab), adding: row("option", context: .workspaceTab)
      ),
      turns: "[\n]\n", into: after)
  }

  @Test func swappedAndShiftedKeysRewriteOnlyTheKeys() throws {
    let lines = """
            "cmd-1": ["workspace_tab.goto", { "index": 1 }], // one
            "cmd-2": ["workspace_tab.goto", { "index": 2 }], // two
      """
    func goto(_ keys: String, _ index: Int) -> KeymapBindingEntry {
      binding(keys, "workspace_tab.goto", in: .workspace, index: index)
    }
    try expect(
      KeymapEdit(
        removing: [goto("cmd-1", 1), goto("cmd-2", 2)],
        adding: [goto("cmd-2", 1), goto("cmd-1", 2)]),
      turns: "[\n\(group("Workspace", lines))\n]\n",
      into: "[\n\(group("Workspace", lines))\n]\n"
        .replacingOccurrences(of: "\"cmd-1\"", with: "\"cmd-X\"")
        .replacingOccurrences(of: "\"cmd-2\"", with: "\"cmd-1\"")
        .replacingOccurrences(of: "\"cmd-X\"", with: "\"cmd-2\""))
  }

  @Test func anEverywhereBindingClearsANarrowNull() throws {
    let before = "[\n\(paneGroup("      \"cmd-y\": null, // off here"))\n]\n"
    let after =
      "[\n\(paneGroup("      // off here"))\n"
      + "  {\n    \"context\": \"Workspace\",\n    \"bindings\": {\n      \"cmd-y\": \"workspace_tab.create\"\n    }\n  },\n]\n"
    try expect(
      KeymapEdit(adding: [binding("cmd-y", "workspace_tab.create", in: .workspace)]), turns: before,
      into: after)
  }

  @Test func aNarrowBindingLeavesAnEverywhereNull() throws {
    let before = "[\n\(group("Workspace", "      \"cmd-r\": null"))\n]\n"
    let after =
      "[\n\(group("Workspace", "      \"cmd-r\": null"))\n\(paneGroup("      \"cmd-r\": \"pane.close\""))\n]\n"
    let returned = try expect(
      KeymapEdit(adding: [binding("cmd-r", "pane.close")]), turns: before, into: after)
    #expect(returned.isEmpty)
  }

  @Test func anEverywhereBindingLeavesANullInThePaneWindows() throws {
    let nulls =
      group("FloatingPane", "      \"cmd-y\": null") + "\n"
      + group("Popup", "      \"cmd-y\": null")
    let returned = try expect(
      KeymapEdit(adding: [binding("cmd-y", "workspace_tab.create", in: .workspace)]),
      turns: "[\n\(nulls)\n]\n",
      into: "[\n\(nulls)\n\(group("Workspace", "      \"cmd-y\": \"workspace_tab.create\""))\n]\n")
    #expect(returned.isEmpty)
  }

  @Test func duplicatesKeepOnlyTheEditedLastLine() throws {
    let before = paneGroup(
      """
            "cmd-y": "pane.close", // first
            "command-y": "pane.split_down", // second
      """)
    try expect(
      KeymapEdit(
        removing: [binding("cmd-y", "pane.split_down")],
        adding: [binding("cmd-y", "pane.split_right")]),
      turns: "[\n\(before)\n]\n",
      into:
        "[\n\(paneGroup("      // first\n      \"command-y\": \"pane.split_right\", // second"))\n]\n"
    )
  }

  @Test func aNullDoesNotLetAnEarlierLineComeBack() throws {
    let before = paneGroup("      \"cmd-y\": \"pane.close\",\n      \"cmd-y\": null, // off")
    let after =
      "[\n\(paneGroup("      // off"))\n"
      + "  {\n    \"context\": \"Workspace\",\n    \"bindings\": {\n      \"cmd-y\": \"workspace_tab.create\"\n    }\n  },\n]\n"
    try expect(
      KeymapEdit(adding: [binding("cmd-y", "workspace_tab.create", in: .workspace)]),
      turns: "[\n\(before)\n]\n", into: after)
  }

  @Test func leaderGroupNamesStayWhenTheirLastBindingGoes() throws {
    let lines = """
            "<leader> g": { "group": "Go" }, // name
            "<leader> g b": "palette.scope.branches"
      """
    let branches = binding("<leader> g b", "palette.scope.branches", in: .workspace)
    try expect(
      KeymapEdit(removing: [branches]),
      turns: "[\n\(group("Workspace", lines))\n]\n",
      into: "[\n\(group("Workspace", "      \"<leader> g\": { \"group\": \"Go\" } // name"))\n]\n")
    try expect(
      KeymapEdit(
        removing: [branches],
        adding: [binding("<leader> g x", "palette.scope.branches", in: .workspace)]),
      turns: "[\n\(group("Workspace", lines))\n]\n",
      into: "[\n\(group("Workspace", lines.replacingOccurrences(of: "g b\"", with: "g x\"")))\n]\n")
  }

  @Test(arguments: [false, true])
  func commasStayValidWhicheverLinesGo(trailing: Bool) throws {
    let keys = ["cmd-y", "cmd-u", "cmd-i"]
    let comma = trailing ? "," : ""
    func file(_ kept: [String]) -> String {
      let lines = keys.map { key in
        let isLast = key == kept.last
        let line =
          kept.contains(key) ? "      \"\(key)\": \"pane.close\"\(isLast ? comma : ",")" : "     "
        return "\(line) // \(key)"
      }
      // A removed line leaves its comment at the line's own indentation: five spaces and the one before `//`.
      return "[\n\(paneGroup(lines.joined(separator: "\n")))\n]\n"
    }
    for removed in [["cmd-y"], ["cmd-u"], ["cmd-i"], ["cmd-u", "cmd-i"], keys] {
      try expect(
        KeymapEdit(removing: removed.map { binding($0, "pane.close") }),
        turns: file(keys), into: file(keys.filter { !removed.contains($0) }))
    }
  }

  @Test func oneLineFilesStayOneLine() throws {
    try expect(
      KeymapEdit(adding: [binding("cmd-y", "pane.close")]),
      turns: "[{\"context\": \"Pane\", \"bindings\": {\"cmd-u\": \"pane.close\"}}]",
      into:
        "[{\"context\": \"Pane\", \"bindings\": {\"cmd-u\": \"pane.close\", \"cmd-y\": \"pane.close\"}}]"
    )
    try expect(
      KeymapEdit(adding: [binding("cmd-y", "browser.back", in: .browserPane)]),
      turns: "[{\"context\": \"Pane\", \"bindings\": {\"cmd-u\": \"pane.close\"}}]",
      into: "[{\"context\": \"Pane\", \"bindings\": {\"cmd-u\": \"pane.close\"}},"
        + " {\"context\": \"BrowserPane\", \"bindings\": {\"cmd-y\": \"browser.back\"}}]")
    try expect(
      KeymapEdit(removing: [binding("cmd-u", "pane.close")]),
      turns:
        "[{\"context\": \"Pane\", \"bindings\": {\"cmd-u\": \"pane.close\", \"cmd-y\": \"pane.close\"}}]",
      into: "[{\"context\": \"Pane\", \"bindings\": { \"cmd-y\": \"pane.close\"}}]")
  }

  @Test func commentsInsideAValueSurviveARewrite() throws {
    let before = paneGroup(
      """
            "cmd-y": [
              "pane.focus_in_slot", // which
              { "index": 1 }
            ],
      """)
    let after = paneGroup(
      """
            "cmd-y":\u{20}
              // which
            "pane.close",
      """)
    try expect(
      KeymapEdit(
        removing: [binding("cmd-y", "pane.focus_in_slot", index: 1)],
        adding: [binding("cmd-y", "pane.close")]),
      turns: "[\n\(before)\n]\n", into: "[\n\(after)\n]\n")
  }

  @Test func theStarterFileTakesANewGroupAfterItsComments() throws {
    let starter = ConfigurationTemplateWriter.keymapTemplate
    let added = """
          // }
          {
            "context": "Pane",
            "bindings": {
              "cmd-j": "pane.split_right"
            }
          }
        ]
      """
    try expect(
      KeymapEdit(adding: [binding("cmd-j", "pane.split_right")]),
      turns: starter, into: starter.replacingOccurrences(of: "    // }\n  ]", with: added))
  }

  @Test func anEmptyGroupTakesTheLine() throws {
    try expect(
      KeymapEdit(adding: [binding("cmd-j", "pane.split_right")]),
      turns: "[\n  {\n    \"context\": \"Pane\",\n    \"bindings\": {}\n  }\n]\n",
      into: "[\n  {\n    \"context\": \"Pane\",\n    \"bindings\": {\n"
        + "      \"cmd-j\": \"pane.split_right\"\n    }\n  }\n]\n")
  }

  @Test func aNewGroupUsesTheFilesTabsAndKeepsLargeNumbers() throws {
    func group(_ context: String, _ lines: String) -> String {
      "\t{\n\t\t\"context\": \"\(context)\",\n\t\t\"bindings\": {\n\(lines)\n\t\t}\n\t}"
    }
    let large = { (context: KeymapContext) in
      KeymapBindingEntry.regular(
        KeymapBinding(
          context: context, shortcut: Shortcut("cmd-y"),
          value: .action("pane.close", payload: ["n": .number(1e300)])))
    }
    let line = "\t\t\t\"cmd-y\": [\"pane.close\", { \"n\": 1e+300 }]"
    try expect(
      KeymapEdit(removing: [large(.pane)], adding: [large(.browserPane)]),
      turns: "[\n\(group("Pane", "\(line),\n\t\t\t\"cmd-u\": \"pane.close\""))\n]\n",
      into:
        "[\n\(group("Pane", "\t\t\t\"cmd-u\": \"pane.close\"")),\n\(group("BrowserPane", line))\n]\n"
    )
  }

  @Test func windowsLineEndingsSurviveAndCommentsEndThere() throws {
    let source =
      "// a\r\n[\r\n  {\r\n    \"context\": \"Pane\", // b\r\n    \"bindings\": {\r\n"
      + "      \"cmd-y\": \"pane.close\" // c\r\n    }\r\n  }\r\n]\r\n"
    try expect(
      KeymapEdit(adding: [binding("cmd-u", "pane.close")]),
      turns: source,
      into: source.replacingOccurrences(
        of: "\"pane.close\" // c\r\n",
        with: "\"pane.close\", // c\r\n      \"cmd-u\": \"pane.close\"\r\n"))
  }
}

extension KeymapSourceEditorSwiftPMTests {
  @Test func keysHeldByAnUnlistedBindingAreRefused() throws {
    let source = "[\n\(paneGroup("      \"cmd-y\": \"pane.close\","))\n]\n"
    try withFile(source) { url in
      #expect(throws: KeymapSourceEditError.unsafeChange) {
        try KeymapSourceEditor().apply(
          KeymapEdit(adding: [binding("cmd-y", "workspace_tab.create", in: .workspace)]), at: url)
      }
      #expect(throws: KeymapSourceEditError.unsafeChange) {
        try KeymapSourceEditor().apply(
          KeymapEdit(adding: [binding("cmd-w", "pane.split_right")]), at: url)
      }
      try #expect(text(url) == source)
    }
  }

  @Test func aRemovedEntryThatIsNoLongerThereIsRefused() throws {
    try withFile("[]") { url in
      #expect(throws: ConfigurationSourceEditError.revisionChanged) {
        try KeymapSourceEditor().apply(
          KeymapEdit(removing: [binding("cmd-y", "pane.close")]), at: url)
      }
      try #expect(text(url) == "[]")
    }
  }

  @Test(arguments: [
    Data("[".utf8), Data("[{\"context\":\"Nowhere\",\"bindings\":{}}]".utf8),
    Data([0xFF, 0xFE, 0x5B]),
  ])
  func aBrokenFileIsRefused(contents: Data) throws {
    try withFile(nil) { url in
      try contents.write(to: url)
      #expect(throws: KeymapSourceEditError.invalidSource) {
        try KeymapSourceEditor().apply(
          KeymapEdit(adding: [binding("cmd-y", "pane.close")]), at: url)
      }
      #expect(try Data(contentsOf: url) == contents)
    }
  }

  @Test(arguments: [
    "[{\"context\":\"Pane\",\"context\":\"Pane\",\"bindings\":{}}]",
    "[{\"context\":\"Pane\",\"bindings\":{},\"bindings\":{}}]",
    "{\"keymap\":[],\"keymap\":[]}",
  ])
  func aFileWithRepeatedMembersIsLeftAlone(source: String) throws {
    try withFile(source) { url in
      #expect(throws: KeymapSourceEditError.unsafeChange) {
        try KeymapSourceEditor().apply(
          KeymapEdit(adding: [binding("cmd-y", "pane.close")]), at: url)
      }
      try #expect(text(url) == source)
    }
  }

  @Test func aMissingFileIsCreatedThenChanged() throws {
    try withFile(nil) { url in
      let entry = binding("cmd-y", "pane.close")
      _ = try KeymapSourceEditor().apply(KeymapEdit(adding: [entry]), at: url)
      try #expect(text(url).contains("\"$schema\""))
      #expect(IbudoKeymapLoader().loadUserLayer(from: url).keymap.bindingEntries == [entry])
    }
  }

  @Test func aReadOnlyFileAndADanglingLinkAreRefused() throws {
    try withFile("[]") { url in
      try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
      let edit = KeymapEdit(adding: [binding("cmd-y", "pane.close")])
      #expect(throws: ConfigurationSourceEditError.notWritable(url.resolvingSymlinksInPath())) {
        try KeymapSourceEditor().apply(edit, at: url)
      }
      try #expect(text(url) == "[]")
      let link = url.deletingLastPathComponent().appendingPathComponent("dangling.jsonc")
      try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "absent")
      #expect(throws: ConfigurationSourceEditError.missingFile) {
        try KeymapSourceEditor().apply(edit, at: link)
      }
      #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "absent")
    }
  }

  @Test func aLinkAndPermissionsSurvive() throws {
    try withFile("[]") { url in
      let link = url.deletingLastPathComponent().appendingPathComponent("link.jsonc")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
      try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
      _ = try KeymapSourceEditor().apply(
        KeymapEdit(adding: [binding("cmd-y", "pane.close")]), at: link)
      try #expect(text(url).contains("cmd-y"))
      #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == url.path)
      let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[
        .posixPermissions]
      #expect((permissions as? NSNumber)?.intValue == 0o640)
    }
  }

  @Test func anEditMadeDuringTheSaveIsKept() throws {
    try withFile("[]") { url in
      let editor = KeymapSourceEditor(beforeCommit: { _ in try Data("[ ]".utf8).write(to: url) })
      #expect(throws: ConfigurationSourceEditError.revisionChanged) {
        try editor.apply(KeymapEdit(adding: [binding("cmd-y", "pane.close")]), at: url)
      }
      try #expect(text(url) == "[ ]")
      #expect(
        try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
          == ["keymap.jsonc"])
    }
  }

  @Test func undoIsRefusedAfterAnotherEdit() throws {
    try withFile("[]") { url in
      let editor = KeymapSourceEditor()
      let save = try editor.apply(KeymapEdit(adding: [binding("cmd-y", "pane.close")]), at: url)
      try Data("[] // theirs".utf8).write(to: url)
      #expect(throws: KeymapSourceEditError.changedSinceSave) { try editor.undo(save) }
      try #expect(text(url) == "[] // theirs")
      try FileManager.default.removeItem(at: url)
      #expect(throws: KeymapSourceEditError.changedSinceSave) { try editor.undo(save) }
    }
  }
}
