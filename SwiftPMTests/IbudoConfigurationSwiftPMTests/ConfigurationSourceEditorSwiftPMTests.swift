import Darwin
import Foundation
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
      #expect(!saved.loadResult.sourcePresence.contains(ConfigurationSetting.fontSize.rawValue))
    }
  }

  @Test func insertionEscapingAndOverrideRemovalPreserveInheritance() throws {
    try withFile("[appearance]\nbackground_glass = \"regular\"\n") { url in
      let editor = ConfigurationSourceEditor()
      let value = "A \\\" Font\nSecond\tFace #1"
      let added = try editor.set(.fontFamily, value: value, expected: editor.read(from: url))
      #expect(added.loadResult.config.terminal.global.fontFamily == value)
      #expect(added.loadResult.sourcePresence.contains(ConfigurationSetting.fontFamily.rawValue))
      let removed = try editor.remove(.fontFamily, expected: added)
      #expect(!removed.loadResult.sourcePresence.contains(ConfigurationSetting.fontFamily.rawValue))
      #expect(removed.source == "[appearance]\nbackground_glass = \"regular\"\n[terminal.profile.global]\n")
    }
  }

  @Test func removalKeepsInlineCommentAndDottedAssignmentWorks() throws {
    try withFile("terminal.profile.global.font_size = 14 # font note\n") { url in
      let editor = ConfigurationSourceEditor()
      let changed = try editor.set(.fontSize, value: "16", expected: editor.read(from: url))
      #expect(changed.source == "terminal.profile.global.font_size = 16 # font note\n")
      let removed = try editor.remove(.fontSize, expected: changed)
      #expect(removed.source == "# font note\n")
      #expect(!removed.loadResult.sourcePresence.contains(ConfigurationSetting.fontSize.rawValue))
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
        try editor.set(.fontSize, value: "16", expected: snapshot)
      }
      #expect(throws: ConfigurationSourceEditError.ambiguousAssignment) {
        try editor.remove(.fontSize, expected: snapshot)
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
      let snapshot = try editor.read(from: url)
      #expect(throws: ConfigurationSourceEditError.notWritable) {
        try editor.set(.backgroundOpacity, value: "0.2", expected: snapshot)
      }
      #expect(try editor.read(from: url) == snapshot)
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
    let fixtures: [(String, ConfigurationSetting)] = [
      ("[terminal]\nprofile = { custom = true }\n", .fontFamily),
      ("appearance = { custom = true }\n", .backgroundOpacity),
      ("terminal.profile = \"custom\"\n", .fontSize),
    ]
    for (source, setting) in fixtures {
      try withFile(source) { url in
        let editor = ConfigurationSourceEditor()
        let snapshot = try editor.read(from: url)
        #expect(throws: ConfigurationSourceEditError.ambiguousAssignment) {
          try editor.set(setting, value: setting.value(in: .defaults), expected: snapshot)
        }
        #expect(try editor.read(from: url) == snapshot)
      }
    }
  }

  @Test func inventoryDefaultsValidateThroughLoader() {
    #expect(ConfigurationSetting.allCases.count == 17)
    // Settings whose default is "absent" have no value to write back.
    for setting in ConfigurationSetting.allCases where setting != .downloadsDirectory {
      let source = setting.rawValue + " = " + setting.tomlValue(setting.value(in: .defaults))
      let result = IbudoConfigLoader().loadConfig(source: source, sourceURL: URL(fileURLWithPath: "/config.toml"))
      #expect(result.state == .loaded)
      #expect(result.config == .defaults)
    }
  }
}
