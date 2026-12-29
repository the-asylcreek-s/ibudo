import Darwin
import Foundation
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("Configuration source editing")
struct ConfigurationSourceEditorSwiftPMTests {
  private func withFile(_ source: String, body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("config.toml")
    try Data(source.utf8).write(to: url)
    try body(url)
  }

  @Test func replacementPreservesUnknownBytesCommentsAndCRLF() throws {
    let original = "# heading\r\n[appearance]\r\n  background_opacity  =  0.5  # keep\r\nunknown = [1, 'two']\r\n"
    try withFile(original) { url in
      let editor = ConfigurationSourceEditor()
      let saved = try editor.set(.backgroundOpacity, value: "0.8", expected: editor.read(from: url))
      #expect(saved.source == original.replacingOccurrences(of: "0.5", with: "0.8"))
      #expect(saved.loadResult.config.appearance.backgroundOpacity == 0.8)
      #expect(!saved.loadResult.sourcePresence.contains(ConfigurationSetting.monoFontSize.rawValue))
    }
  }

  @Test func insertionEscapingAndOverrideRemovalPreserveInheritance() throws {
    try withFile("[appearance]\nbackground_glass = \"regular\"\n") { url in
      let editor = ConfigurationSourceEditor()
      let value = "A \\\" Font\nSecond\tFace #1"
      let added = try editor.set(.monoFont, value: value, expected: editor.read(from: url))
      #expect(added.loadResult.config.appearance.monoFont == value)
      #expect(added.loadResult.sourcePresence.contains(ConfigurationSetting.monoFont.rawValue))
      let removed = try editor.remove(.monoFont, expected: added)
      #expect(!removed.loadResult.sourcePresence.contains(ConfigurationSetting.monoFont.rawValue))
      #expect(removed.source == "[appearance]\nbackground_glass = \"regular\"\n")
    }
  }

  @Test func removalKeepsInlineCommentAndDottedAssignmentWorks() throws {
    try withFile("appearance.mono_font_size = 14 # font note\n") { url in
      let editor = ConfigurationSourceEditor()
      let changed = try editor.set(.monoFontSize, value: "16", expected: editor.read(from: url))
      #expect(changed.source == "appearance.mono_font_size = 16 # font note\n")
      let removed = try editor.remove(.monoFontSize, expected: changed)
      #expect(removed.source == "# font note\n")
      #expect(!removed.loadResult.sourcePresence.contains(ConfigurationSetting.monoFontSize.rawValue))
    }
  }

  @Test func settingAndResettingStripTheLegacyKey() throws {
    let legacy = "[terminal.profile.global]\nfont_family = \"Maple Mono\"\nfont_size = 13\n"
    try withFile(legacy) { url in
      let editor = ConfigurationSourceEditor()
      let set = try editor.set(.monoFont, value: "Commit Mono", expected: editor.read(from: url))
      #expect(!set.source.contains("font_family"))
      #expect(set.source.contains("font_size = 13"))
      #expect(set.loadResult.config.appearance.monoFont == "Commit Mono")
      #expect(set.loadResult.config.appearance.monoFontSize == 13)
      let reset = try editor.reset(.monoFont, expected: set)
      #expect(reset.loadResult.config.appearance.monoFont == nil)
      #expect(!reset.loadResult.sourcePresence.contains(ConfigurationSetting.monoFont.rawValue))
    }
    try withFile(legacy) { url in
      let editor = ConfigurationSourceEditor()
      let reset = try editor.remove(.monoFontSize, expected: editor.read(from: url))
      #expect(!reset.source.contains("font_size"))
      #expect(reset.source.contains("font_family = \"Maple Mono\""))
      #expect(reset.loadResult.config.appearance.monoFontSize == nil)
      #expect(!reset.loadResult.sourcePresence.contains(ConfigurationSetting.monoFontSize.rawValue))
      #expect(reset.loadResult.sourcePresence.contains(ConfigurationSetting.monoFont.rawValue))
    }
  }

  @Test func changingAFamilyClearsItsSavedStyleOnly() throws {
    let source = """
      [appearance]
      mono_font = "Maple Mono"
      mono_font_style = "Italic"
      ui_font = "Inter"
      ui_font_style = "Light"
      """
    try withFile(source) { url in
      let editor = ConfigurationSourceEditor()
      let mono = try editor.set(.monoFont, value: "Menlo", expected: editor.read(from: url))
      #expect(mono.loadResult.config.appearance.monoFont == "Menlo")
      #expect(mono.loadResult.config.appearance.monoFontStyle == nil)
      #expect(mono.loadResult.config.appearance.uiFontStyle == "Light")
      let ui = try editor.remove(.uiFont, expected: mono)
      #expect(ui.loadResult.config.appearance.uiFont == nil)
      #expect(ui.loadResult.config.appearance.uiFontStyle == nil)
    }
  }

  @Test func resettingAFamilyClearsItsStyle() throws {
    try withFile("[appearance]\nmono_font = \"Maple Mono\"\nmono_font_style = \"Italic\"\n") { url in
      let editor = ConfigurationSourceEditor()
      let reset = try editor.remove(.monoFont, expected: editor.read(from: url))
      #expect(reset.loadResult.config.appearance.monoFontStyle == nil)
    }
  }

  @Test func resettingTheSameFamilyKeepsItsStyle() throws {
    try withFile("[appearance]\nmono_font = \"Maple Mono\"\nmono_font_style = \"Italic\"\n") { url in
      let editor = ConfigurationSourceEditor()
      let same = try editor.set(.monoFont, value: "Maple Mono", expected: editor.read(from: url))
      #expect(same.loadResult.config.appearance.monoFontStyle == "Italic")
    }
  }

  @Test func settingOnlyAStyleLeavesTheFamily() throws {
    try withFile("[appearance]\nmono_font = \"Maple Mono\"\n") { url in
      let editor = ConfigurationSourceEditor()
      let styled = try editor.set(.monoFontStyle, value: "Bold", expected: editor.read(from: url))
      #expect(styled.loadResult.config.appearance.monoFont == "Maple Mono")
      #expect(styled.loadResult.config.appearance.monoFontStyle == "Bold")
    }
  }

  @Test func downloadsDirectoryRoundTripsAndClearingRemovesTheKey() throws {
    try withFile("[appearance]\nbackground_glass = \"regular\"\n") { url in
      let editor = ConfigurationSourceEditor()
      let key = ConfigurationSetting.downloadsDirectory.rawValue
      #expect(ConfigurationSetting.downloadsDirectory.allowsRemoval)
      #expect(ConfigurationSetting.downloadsDirectory.applyTiming == .live)
      let added = try editor.set(.downloadsDirectory, value: "~/Downloads", expected: editor.read(from: url))
      #expect(added.loadResult.state == .loaded)
      #expect(added.loadResult.config.downloads.directory == "~/Downloads")
      #expect(added.loadResult.sourcePresence.contains(key))
      #expect(ConfigurationSetting.downloadsDirectory.value(in: added.loadResult.config) == "~/Downloads")
      let cleared = try editor.reset(.downloadsDirectory, expected: added)
      #expect(cleared.loadResult.state == .loaded)
      #expect(cleared.loadResult.config.downloads.directory == nil)
      #expect(!cleared.loadResult.sourcePresence.contains(key))
      #expect(!cleared.source.contains("directory"))
      #expect(ConfigurationSetting.downloadsDirectory.value(in: cleared.loadResult.config) == "")
    }
  }

  @Test func downloadsDirectoryEditsAnExistingTableAndRejectsRelativeOrEmptyPaths() throws {
    try withFile("[downloads]\ndirectory = \"/tmp/old\" # keep\n") { url in
      let editor = ConfigurationSourceEditor()
      let snapshot = try editor.read(from: url)
      let changed = try editor.set(.downloadsDirectory, value: "/tmp/new", expected: snapshot)
      #expect(changed.source == "[downloads]\ndirectory = \"/tmp/new\" # keep\n")
      for value in ["Downloads", "./out", "", "  ", " /tmp/dl"] {
        #expect(throws: ConfigurationSourceEditError.invalidValueMessage("Use a full path, like ~/Downloads.")) {
          try editor.set(.downloadsDirectory, value: value, expected: changed)
        }
      }
      #expect(try editor.read(from: url) == changed)
    }
  }

  @Test func chosenFolderIsStoredWithTildeOnlyUnderHome() {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    #expect(ConfigurationSetting.storedFolderPath(home + "/Downloads") == "~/Downloads")
    #expect(ConfigurationSetting.storedFolderPath("/Volumes/Data/dl") == "/Volumes/Data/dl")
  }

  @Test func invalidDraftAndInvalidSourceNeverWrite() throws {
    try withFile("[appearance]\nbackground_opacity = 0.5\n") { url in
      let editor = ConfigurationSourceEditor()
      let snapshot = try editor.read(from: url)
      for value in ["2", "nan", "0.2\nbackground_glass = \"off\"", "0.2 # comment"] {
        #expect(throws: ConfigurationSourceEditError.invalidValue) {
          try editor.set(.backgroundOpacity, value: value, expected: snapshot)
        }
      }
      #expect(try editor.read(from: url) == snapshot)
    }
    try withFile("[appearance]\nbackground_opacity = nope\n") { url in
      let editor = ConfigurationSourceEditor()
      let snapshot = try editor.read(from: url)
      #expect(throws: ConfigurationSourceEditError.invalidSource) {
        try editor.set(.backgroundOpacity, value: "0.2", expected: snapshot)
      }
      #expect(try editor.read(from: url) == snapshot)
    }
  }

  @Test func duplicateTargetRefusesReplacementAndRemoval() throws {
    try withFile("terminal.profile.global.font_size = 12\n[terminal.profile.global]\nfont_size = 14\n") { url in
      let editor = ConfigurationSourceEditor()
      let snapshot = try editor.read(from: url)
      #expect(throws: ConfigurationSourceEditError.ambiguousAssignment) {
        try editor.set(.monoFontSize, value: "16", expected: snapshot)
      }
      #expect(throws: ConfigurationSourceEditError.ambiguousAssignment) {
        try editor.remove(.monoFontSize, expected: snapshot)
      }
      #expect(try editor.read(from: url) == snapshot)
    }
  }

  @Test func interveningExternalWriteRefusesSave() throws {
    try withFile("") { url in
      let editor = ConfigurationSourceEditor()
      let snapshot = try editor.read(from: url)
      try Data("# external edit\n".utf8).write(to: url)
      #expect(throws: ConfigurationSourceEditError.revisionChanged) {
        try editor.set(.backgroundOpacity, value: "0.2", expected: snapshot)
      }
      #expect(try String(contentsOf: url, encoding: .utf8) == "# external edit\n")
    }
  }

  @Test func symlinkAndPermissionsSurviveAtomicReplacement() throws {
    try withFile("") { url in
      let link = url.deletingLastPathComponent().appendingPathComponent("link.toml")
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
      try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
      let editor = ConfigurationSourceEditor()
      let saved = try editor.set(.backgroundOpacity, value: "0.2", expected: editor.read(from: link))
      #expect(saved.loadResult.config.appearance.backgroundOpacity == 0.2)
      #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == url.path)
      let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
      #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o640)
      #expect(try String(contentsOf: url, encoding: .utf8) == saved.source)
    }
  }

  @Test func readOnlyAndBrokenLinkRefuseWrites() throws {
    try withFile("") { url in
      let editor = ConfigurationSourceEditor()
      try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
      // Home Manager style: the config path is a link to a read-only file; the error names the file.
      let managed = url.deletingLastPathComponent().appendingPathComponent("managed.toml")
      try FileManager.default.createSymbolicLink(at: managed, withDestinationURL: url)
      let snapshot = try editor.read(from: managed)
      #expect(throws: ConfigurationSourceEditError.notWritable(url.resolvingSymlinksInPath())) {
        try editor.set(.backgroundOpacity, value: "0.2", expected: snapshot)
      }
      #expect(try editor.read(from: managed) == snapshot)
      let link = url.deletingLastPathComponent().appendingPathComponent("broken.toml")
      try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "absent.toml")
      #expect(throws: ConfigurationSourceEditError.missingFile) { try editor.read(from: link) }
      #expect(throws: ConfigurationSourceEditError.fileAlreadyExists) {
        try editor.createDefaultFile(.config, at: link)
      }
      #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "absent.toml")
    }
  }

  @Test func selectedDefaultCreationIsCreateOnly() throws {
    try withFile("") { url in
      let editor = ConfigurationSourceEditor()
      #expect(throws: ConfigurationSourceEditError.fileAlreadyExists) {
        try editor.createDefaultFile(.config, at: url)
      }
      let keymap = url.deletingLastPathComponent().appendingPathComponent("keymap.jsonc")
      try editor.createDefaultFile(.keymap, at: keymap)
      #expect(try String(contentsOf: keymap, encoding: .utf8) == ConfigurationTemplateWriter.keymapTemplate)
      #expect(try String(contentsOf: url, encoding: .utf8) == "")
    }
  }

  @Test func ambiguousMultilineUnknownSourceRefusesEdit() throws {
    let source = "[custom]\ntext = \"\"\"\n[appearance]\nbackground_opacity = 0.5\n# \"\"\"\n"
    try withFile(source) { url in
      let editor = ConfigurationSourceEditor()
      let snapshot = try editor.read(from: url)
      #expect(throws: ConfigurationSourceEditError.ambiguousAssignment) {
        try editor.set(.backgroundOpacity, value: "0.2", expected: snapshot)
      }
      #expect(try editor.read(from: url) == snapshot)
    }
  }

  @Test func multilineArraysAreReplacedAndRemovedWhole() throws {
    let source =
      "[files]\r\n  noise = [\r\n    \"a]#\",\r\n    \"b\",\r\n"
      + "]\r\nshow_noise = true\r\n"
    let fixtures: [(replacement: String?, source: String, expected: String)] = [
      (#"["c"]"#, source, "[files]\r\n  noise = [\"c\"]\r\nshow_noise = true\r\n"),
      (nil, source, "[files]\r\nshow_noise = true\r\n"),
      (#"["c"]"#, "files.noise = [\n  \"a\",\n] # mine\n", "files.noise = [\"c\"] # mine\n"),
      (nil, "[files]\n  noise = [\n    \"a\",\n  ] # mine\n", "[files]\n  # mine\n"),
      (#"["c"]"#, "files.noise = ['#', ']'] # mine", "files.noise = [\"c\"] # mine"),
    ]
    for fixture in fixtures {
      let result = try ConfigurationSourceMutation.replace(
        settingKey: "files.noise", replacement: fixture.replacement, source: fixture.source)
      #expect(result == fixture.expected)
    }
  }

  @Test func noiseNamesWithQuotesAndCommentSignsSurviveASaveAndResetRemovesTheKey() throws {
    let names = [#"a "b" \c"#, "#d", "e'f]", ".git"]
    try withFile("[files]\nshow_noise = true\n") { url in
      let editor = ConfigurationSourceEditor()
      var saved = try editor.set(
        .noise, value: ConfigurationSetting.namesText(names), expected: editor.read(from: url))
      #expect(saved.loadResult.config.files.noise == names)
      #expect(ConfigurationSetting.names(in: ConfigurationSetting.noise.value(in: saved.loadResult.config)) == names)
      saved = try editor.set(.noise, value: ConfigurationSetting.namesText([]), expected: saved)
      #expect(saved.source == "[files]\nshow_noise = true\nnoise = []\n")
      #expect(saved.loadResult.config.files.noise == [])
      saved = try editor.remove(.noise, expected: saved)
      #expect(saved.source == "[files]\nshow_noise = true\n")
      #expect(saved.loadResult.config.files.noise == IbudoConfig.defaults.files.noise)
    }
  }

  @Test func aNoisePathIsRefusedWithAReason() throws {
    try withFile("") { url in
      let editor = ConfigurationSourceEditor()
      let snapshot = try editor.read(from: url)
      #expect(throws: ConfigurationSourceEditError.invalidValueMessage("Use a name, not a path.")) {
        try editor.set(.noise, value: #"["a/b"]"#, expected: snapshot)
      }
      #expect(try editor.read(from: url) == snapshot)
    }
  }

  @Test(arguments: ["\"z\"", nil])
  func aCommentInsideAnArrayRefusesItsEdit(replacement: String?) {
    #expect(throws: ConfigurationSourceEditError.commentInArray) {
      try ConfigurationSourceMutation.replace(
        settingKey: "files.noise", replacement: replacement,
        source: "files.noise = [\n  \"a\", # why\n]\n")
    }
  }

  @Test func arrayLinesAreNeverSectionsAssignmentsOrInsertionPoints() throws {
    let array = "[files]\nunknown = [\n  [1],\n  \"show_noise = false\"\n]\n"
    let next = "[git]\nshow_author_photos = true\n"
    let inserted = try ConfigurationSourceMutation.replace(
      settingKey: "files.show_noise", replacement: "true", source: array + next)
    #expect(inserted == array + "show_noise = true\n" + next)
    let replaced = try ConfigurationSourceMutation.replace(
      settingKey: "files.show_noise", replacement: "false", source: inserted)
    #expect(replaced == array + "show_noise = false\n" + next)
  }

  @Test func missingKeyUsesExistingTable() throws {
    try withFile("# comment\n[appearance]\nbackground_glass = \"regular\"\n") { url in
      let editor = ConfigurationSourceEditor()
      let saved = try editor.set(.backgroundOpacity, value: "0.2", expected: editor.read(from: url))
      #expect(saved.source == "# comment\n[appearance]\nbackground_glass = \"regular\"\nbackground_opacity = 0.2\n")
    }
  }

  @Test func aclAndOwnershipSurviveReplacement() throws {
    try withFile("") { url in
      let acl = try #require(acl_from_text("!#acl 1\nuser:FFFFEEEE-DDDD-CCCC-BBBB-AAAA00000000:root:0:allow:read\n"))
      defer { acl_free(UnsafeMutableRawPointer(acl)) }
      #expect(acl_set_file(url.path, ACL_TYPE_EXTENDED, acl) == 0)
      let before = try FileManager.default.attributesOfItem(atPath: url.path)
      let editor = ConfigurationSourceEditor()
      _ = try editor.set(.backgroundOpacity, value: "0.2", expected: editor.read(from: url))
      let after = try FileManager.default.attributesOfItem(atPath: url.path)
      #expect(before[.ownerAccountID] as? NSNumber == after[.ownerAccountID] as? NSNumber)
      #expect(before[.groupOwnerAccountID] as? NSNumber == after[.groupOwnerAccountID] as? NSNumber)
      let savedACL = try #require(acl_get_file(url.path, ACL_TYPE_EXTENDED))
      defer { acl_free(UnsafeMutableRawPointer(savedACL)) }
      let savedText = try #require(acl_to_text(savedACL, nil))
      defer { acl_free(savedText) }
      #expect(String(cString: savedText).contains("allow:read"))
    }
  }

  @Test func finalRevisionCheckAndStagingFailureLeaveSourceIntact() throws {
    try withFile("") { url in
      let original = try ConfigurationSourceEditor().read(from: url)
      let conflict = ConfigurationSourceEditor(beforeCommit: { _ in
        try Data("# intervening edit\n".utf8).write(to: url)
      })
      #expect(throws: ConfigurationSourceEditError.revisionChanged) {
        try conflict.set(.backgroundOpacity, value: "0.2", expected: original)
      }
      #expect(try String(contentsOf: url, encoding: .utf8) == "# intervening edit\n")
      let failure = ConfigurationSourceEditor(beforeCommit: { _ in
        throw CocoaError(.fileWriteUnknown)
      })
      let latest = try failure.read(from: url)
      #expect(throws: CocoaError.self) {
        try failure.set(.backgroundOpacity, value: "0.2", expected: latest)
      }
      #expect(try failure.read(from: url) == latest)
      #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == ["config.toml"])
    }
  }

  @Test func ancestorAssignmentsRefuseInsertion() throws {
    let fixtures: [(String, ConfigurationSetting, String)] = [
      ("[terminal]\nprofile = { custom = true }\n", .monoFont, "Maple Mono"),
      ("appearance = { custom = true }\n", .backgroundOpacity, "0.5"),
      ("terminal.profile = \"custom\"\n", .monoFontSize, "13"),
    ]
    for (source, setting, value) in fixtures {
      try withFile(source) { url in
        let editor = ConfigurationSourceEditor()
        let snapshot = try editor.read(from: url)
        #expect(throws: ConfigurationSourceEditError.ambiguousAssignment) {
          try editor.set(setting, value: value, expected: snapshot)
        }
        #expect(try editor.read(from: url) == snapshot)
      }
    }
  }

  @Test func inventoryDefaultsValidateThroughLoader() {
    #expect(ConfigurationSetting.allCases.count == 43)
    // Settings whose default is "absent" have no value to write back.
    for setting in ConfigurationSetting.allCases {
      let value = setting.value(in: .defaults)
      guard !value.isEmpty else { continue }
      let source = setting.rawValue + " = " + setting.tomlValue(value)
      let result = IbudoConfigLoader().loadConfig(source: source, sourceURL: URL(fileURLWithPath: "/config.toml"))
      #expect(result.state == .loaded)
      #expect(result.config == .defaults)
    }
  }

  @Test func aThemePickWritesBothKeysIntoAnExistingOrMissingAppearanceSection() throws {
    try withFile("[appearance]\n# keep\nbackground_glass = \"regular\"\n") { url in
      let editor = ConfigurationSourceEditor()
      let saved = try editor.setTheme(.ghostty("Dracula"), expected: editor.read(from: url))
      #expect(saved.loadResult.config.appearance.themeSource == .ghostty)
      #expect(saved.loadResult.config.appearance.pickedThemeID == "ghostty:Dracula")
      #expect(saved.source.contains("# keep\n"))
      let qualified = try editor.setTheme(.qualified("installed:mine"), expected: saved)
      #expect(qualified.loadResult.config.appearance.themeSource == .vscode)
      #expect(qualified.loadResult.config.appearance.pickedThemeID == "installed:mine")
    }
    try withFile("[browser]\ndefault_search_engine = \"google\"\n") { url in
      let editor = ConfigurationSourceEditor()
      let saved = try editor.setTheme(.ghostty("gruvbox"), expected: editor.read(from: url))
      #expect(saved.loadResult.config.appearance.pickedThemeID == "ghostty:gruvbox")
      #expect(saved.loadResult.config.browser.defaultSearchEngine == .google)
    }
  }

  @Test func theDefaultPickRemovesTheThemeAndKeepsComments() throws {
    let original = "[appearance]\n# note\ntheme_source = \"ghostty\"\ntheme = \"gruvbox\" # mine\n"
    try withFile(original) { url in
      let editor = ConfigurationSourceEditor()
      let saved = try editor.setTheme(.default, expected: editor.read(from: url))
      #expect(saved.source == "[appearance]\n# note\ntheme_source = \"default\"\n# mine\n")
      #expect(saved.loadResult.config.appearance.pickedThemeID == nil)
    }
  }

  @Test func aThemePickWithAnAmbiguousThemeLineLeavesTheFileUnchanged() throws {
    let original = "[appearance]\ntheme = \"a\"\ntheme = \"b\"\n"
    try withFile(original) { url in
      let editor = ConfigurationSourceEditor()
      let snapshot = try editor.read(from: url)
      #expect(throws: ConfigurationSourceEditError.ambiguousAssignment) {
        try editor.setTheme(.ghostty("c"), expected: snapshot)
      }
      #expect(try String(contentsOf: url, encoding: .utf8) == original)
    }
  }

  @Test func namesWithAColonOrQuoteRoundTripToThePickedID() throws {
    try withFile("[appearance]\n") { url in
      let editor = ConfigurationSourceEditor()
      var snapshot = try editor.read(from: url)
      for name in ["Analog Heartbeat: Phosphor", "Say \"Hi\" \\ #1"] {
        snapshot = try editor.setTheme(.ghostty(name), expected: snapshot)
        #expect(snapshot.loadResult.config.appearance.pickedThemeID == "ghostty:\(name)")
      }
    }
  }

  @Test func aNewProgramIsAppendedWithoutItsDefaults() throws {
    try withFile("") { url in
      let editor = ConfigurationSourceEditor()
      let saved = try editor.addProgram(
        TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit"),
        expected: editor.read(from: url))
      #expect(
        saved.source == "[terminal.programs.lazygit]\nname = \"Lazygit\"\ncommand = \"lazygit\"\n")
    }
    let original = "# mine\r\n[terminal]\r\n# new_tab_position = \"end\"\r\n"
    try withFile(original) { url in
      let editor = ConfigurationSourceEditor()
      let program = TerminalProgram(
        id: "tests", name: "Say \"hi\" # now", command: #"printf 'a\n' "\$HOME""#,
        folder: "~/site", openIn: .splitDown, closeOnQuit: false)
      let saved = try editor.addProgram(program, expected: editor.read(from: url))
      #expect(saved.source.hasPrefix(original + "\r\n[terminal.programs.tests]\r\n"))
      #expect(saved.source.hasSuffix("open_in = \"split_down\"\r\nclose_on_quit = false\r\n"))
      #expect(saved.loadResult.config.terminal.programs == [program])
    }
  }

  @Test func changingAProgramWritesOnlyWhatChanged() throws {
    let original = """
      [terminal.programs.dev]
      name = "Dev" # keep
      command = "npm run dev"
      folder = "~/site"
      open_in = "tab"
      color = "red"

      # about the next one
      [terminal.programs.top]
      name = "Top"
      command = "top"

      """
    try withFile(original) { url in
      let editor = ConfigurationSourceEditor()
      var snapshot = try editor.read(from: url)
      let dev = try #require(snapshot.loadResult.config.terminal.programs.first)
      var changed = dev
      changed.name = "Dev server"
      changed.folder = nil
      changed.openIn = .pane
      changed.closeOnQuit = false
      snapshot = try editor.updateProgram(changed, from: dev, expected: snapshot)
      #expect(
        snapshot.source
          == original
          .replacingOccurrences(of: "\"Dev\" # keep", with: "\"Dev server\" # keep")
          .replacingOccurrences(of: "folder = \"~/site\"\n", with: "")
          .replacingOccurrences(of: "open_in = \"tab\"", with: "open_in = \"pane\"")
          .replacingOccurrences(
            of: "color = \"red\"\n", with: "color = \"red\"\nclose_on_quit = false\n"))
      #expect(snapshot.loadResult.config.terminal.programs.first == changed)
    }
  }

  @Test func removingAProgramKeepsItsNeighbours() throws {
    let source = """
      terminal.programs.dev.folder = "/tmp"

      [terminal.programs.dev]
      name = "Dev"
      # inside
      command = "dev"

      # about the next one
      [terminal.programs.top]
      name = "Top"
      command = "top"

      """
    try withFile(source) { url in
      let editor = ConfigurationSourceEditor()
      var snapshot = try editor.removeProgram(id: "dev", expected: editor.read(from: url))
      #expect(
        snapshot.source
          == "\n# about the next one\n[terminal.programs.top]\nname = \"Top\"\ncommand = \"top\"\n")
      snapshot = try editor.removeProgram(id: "top", expected: snapshot)
      #expect(snapshot.source == "\n# about the next one\n")
      #expect(snapshot.loadResult.config.terminal.programs.isEmpty)
    }
  }

  @Test func programIDsComeFromTheNameAndNeverCollide() {
    func id(_ name: String, _ taken: Set<String> = []) -> String {
      ConfigurationSourceEditor.programID(named: name, taken: taken)
    }
    #expect(id("Éditeur de Zoë (v2)") == "editeur-de-zoe-v2")
    #expect(id("日本") == "program")
    #expect(id("Lazygit", ["lazygit", "lazygit-2"]) == "lazygit-3")
    let long = String(repeating: "a", count: 80)
    #expect(id(long).count == 64)
    #expect(id(long, [id(long)]) == String(repeating: "a", count: 62) + "-2")
  }

  @Test(arguments: [
    TerminalProgram(id: "p", name: "  ", command: "top"),
    TerminalProgram(id: "p", name: "P", command: ""),
    TerminalProgram(id: "p", name: "P", command: "a\nb"),
    TerminalProgram(id: "p", name: "P\u{2028}", command: "b"),
    TerminalProgram(id: "p", name: "P", command: "echo '''"),
    TerminalProgram(id: "p", name: "P", command: "top", folder: "site"),
  ])
  func aProgramTheLoaderWouldRefuseIsNeverWritten(program: TerminalProgram) throws {
    try withFile("") { url in
      let editor = ConfigurationSourceEditor()
      let snapshot = try editor.read(from: url)
      #expect {
        try editor.addProgram(program, expected: snapshot)
      } throws: {
        if case .invalidValueMessage = $0 as? ConfigurationSourceEditError { true } else { false }
      }
      #expect(try editor.read(from: url) == snapshot)
    }
  }

  @Test func programEditsRefuseAFileChangedOutside() throws {
    try withFile("[terminal.programs.top]\nname = \"Top\"\ncommand = \"top\"\n") { url in
      let editor = ConfigurationSourceEditor()
      let snapshot = try editor.read(from: url)
      let top = try #require(snapshot.loadResult.config.terminal.programs.first)
      try Data("# outside\n".utf8).write(to: url)
      var changed = top
      changed.name = "Htop"
      #expect(throws: ConfigurationSourceEditError.revisionChanged) {
        try editor.updateProgram(changed, from: top, expected: snapshot)
      }
      // Gone from the file by the time the edit starts.
      #expect(throws: ConfigurationSourceEditError.revisionChanged) {
        try editor.updateProgram(changed, from: top, expected: editor.read(from: url))
      }
      #expect(try String(contentsOf: url, encoding: .utf8) == "# outside\n")
    }
  }
}
