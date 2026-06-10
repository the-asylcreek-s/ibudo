# Ibudo Settings Keymaps 01 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add Ibudo's TOML config and JSONC keymap bootstrap, validation, fallback, diagnostics, explicit reload, and narrow launch logging.

**Architecture:** Keep config/keymap loading inside `IbudoStorage`, below UI and app shell views. Use focused Foundation-only parsers for Ibudo's initial TOML subset and JSONC keymap shape, returning typed effective state and diagnostics instead of mutating UI or Activity Log. Add a small `ConfigurationLaunchBootstrap` bridge in the executable target before storage bootstrap.

**Tech Stack:** Swift 6, Foundation, XCTest, Xcode macOS project, JSONSerialization, existing `IbudoCore` diagnostics primitives.

---

## Execution Rules

- Do not commit unless the user explicitly asks.
- Use TDD for behavior changes: write the failing test, run it, implement, rerun.
- Keep `IbudoStorage` free of SwiftUI and AppKit.
- Use injected temp config roots in tests.
- Do not add file watchers, settings UI, command routing, action registry validation, Activity Log writes, or Ghostty reload behavior.
- Invalid user-authored files must stay untouched.

## Files

- Create: `IbudoStorage/Configuration/ConfigurationDiagnostic.swift`
- Create: `IbudoStorage/Configuration/ConfigurationPathResolver.swift`
- Create: `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift`
- Create: `IbudoStorage/Configuration/IbudoConfig.swift`
- Create: `IbudoStorage/Configuration/SimpleTomlParser.swift`
- Create: `IbudoStorage/Configuration/IbudoConfigLoader.swift`
- Create: `IbudoStorage/Configuration/IbudoKeymap.swift`
- Create: `IbudoStorage/Configuration/JSONCPreprocessor.swift`
- Create: `IbudoStorage/Configuration/IbudoKeymapLoader.swift`
- Create: `IbudoStorage/Configuration/ConfigurationBootstrapper.swift`
- Create: `Ibudo/ConfigurationLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoAppShell/Lifecycle/AppLifecycleLogger.swift`
- Create: `IbudoTests/Configuration/ConfigurationPathResolverTests.swift`
- Create: `IbudoTests/Configuration/ConfigurationTemplateWriterTests.swift`
- Create: `IbudoTests/Configuration/IbudoConfigLoaderTests.swift`
- Create: `IbudoTests/Configuration/IbudoKeymapLoaderTests.swift`
- Create: `IbudoTests/Configuration/ConfigurationBootstrapperTests.swift`
- Create: `IbudoTests/ConfigurationLaunchBootstrapTests.swift`

## Task 1: Path Resolution And Starter Templates

**Files:**

- Create: `IbudoTests/Configuration/ConfigurationPathResolverTests.swift`
- Create: `IbudoTests/Configuration/ConfigurationTemplateWriterTests.swift`
- Create: `IbudoStorage/Configuration/ConfigurationPathResolver.swift`
- Create: `IbudoStorage/Configuration/ConfigurationTemplateWriter.swift`

- [ ] **Step 1: Write failing path resolver tests**

```swift
import XCTest

@testable import IbudoStorage

final class ConfigurationPathResolverTests: XCTestCase {
  func testProductionPathsUseConfigIbudoFolder() throws {
    let resolver = ConfigurationPathResolver.production()
    let paths = try resolver.paths()

    XCTAssertEqual(paths.configURL.lastPathComponent, "config.toml")
    XCTAssertEqual(paths.keymapURL.lastPathComponent, "keymap.jsonc")
    XCTAssertEqual(paths.configURL.deletingLastPathComponent().lastPathComponent, "ibudo")
    XCTAssertTrue(paths.configURL.path.contains("/.config/ibudo/"))
  }

  func testTestingRootUsesInjectedDirectory() throws {
    let root = URL(fileURLWithPath: "/tmp/ibudo-config-test", isDirectory: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()

    XCTAssertEqual(paths.configURL, root.appendingPathComponent("config.toml"))
    XCTAssertEqual(paths.keymapURL, root.appendingPathComponent("keymap.jsonc"))
  }
}
```

- [ ] **Step 2: Run the red path tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-path-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ConfigurationPathResolverTests
```

Expected: FAIL because `ConfigurationPathResolver` does not exist.

- [ ] **Step 3: Implement `ConfigurationPathResolver`**

```swift
import Foundation

public struct ConfigurationPaths: Equatable, Sendable {
  public let configURL: URL
  public let keymapURL: URL
}

public struct ConfigurationPathResolver {
  private let explicitConfigRootURL: URL?
  private let fileManager: FileManager

  public static func production(fileManager: FileManager = .default) -> ConfigurationPathResolver {
    ConfigurationPathResolver(explicitConfigRootURL: nil, fileManager: fileManager)
  }

  public static func testing(
    configRootURL: URL,
    fileManager: FileManager = .default
  ) -> ConfigurationPathResolver {
    ConfigurationPathResolver(explicitConfigRootURL: configRootURL, fileManager: fileManager)
  }

  private init(explicitConfigRootURL: URL?, fileManager: FileManager) {
    self.explicitConfigRootURL = explicitConfigRootURL
    self.fileManager = fileManager
  }

  public func paths() throws -> ConfigurationPaths {
    let rootURL: URL
    if let explicitConfigRootURL {
      rootURL = explicitConfigRootURL
    } else {
      rootURL = fileManager.homeDirectoryForCurrentUser
        .appendingPathComponent(".config", isDirectory: true)
        .appendingPathComponent("ibudo", isDirectory: true)
    }

    return ConfigurationPaths(
      configURL: rootURL.appendingPathComponent("config.toml", isDirectory: false),
      keymapURL: rootURL.appendingPathComponent("keymap.jsonc", isDirectory: false)
    )
  }

  public func createConfigDirectoryIfNeeded() throws {
    try fileManager.createDirectory(
      at: paths().configURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
  }
}
```

- [ ] **Step 4: Run the path tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-path-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ConfigurationPathResolverTests
```

Expected: PASS.

- [ ] **Step 5: Write failing template writer tests**

```swift
import XCTest

@testable import IbudoStorage

final class ConfigurationTemplateWriterTests: XCTestCase {
  func testCreatesMissingConfigAndKeymapTemplates() throws {
    let root = temporaryDirectory()
    let resolver = ConfigurationPathResolver.testing(configRootURL: root)
    let paths = try resolver.paths()

    let result = try ConfigurationTemplateWriter().writeMissingTemplates(paths: paths)

    XCTAssertEqual(result.createdFiles, [.config, .keymap])
    XCTAssertTrue(FileManager.default.fileExists(atPath: paths.configURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: paths.keymapURL.path))
    XCTAssertTrue(try String(contentsOf: paths.configURL).contains("background_opacity = 0.5"))
    XCTAssertTrue(try String(contentsOf: paths.keymapURL).contains("\"cmd-p\": \"command_palette.open\""))
  }

  func testDoesNotOverwriteExistingFiles() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let resolver = ConfigurationPathResolver.testing(configRootURL: root)
    let paths = try resolver.paths()
    try "broken but user-authored".write(to: paths.configURL, atomically: true, encoding: .utf8)
    try "[]".write(to: paths.keymapURL, atomically: true, encoding: .utf8)

    let result = try ConfigurationTemplateWriter().writeMissingTemplates(paths: paths)

    XCTAssertTrue(result.createdFiles.isEmpty)
    XCTAssertEqual(try String(contentsOf: paths.configURL), "broken but user-authored")
    XCTAssertEqual(try String(contentsOf: paths.keymapURL), "[]")
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-configuration-template-tests-\(UUID().uuidString)", isDirectory: true)
  }
}
```

- [ ] **Step 6: Run the red template tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-template-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ConfigurationTemplateWriterTests
```

Expected: FAIL because `ConfigurationTemplateWriter` does not exist.

- [ ] **Step 7: Implement `ConfigurationTemplateWriter`**

```swift
import Foundation

public enum ConfigurationTemplateFile: String, Hashable, Sendable {
  case config
  case keymap
}

public struct ConfigurationTemplateWriteResult: Equatable, Sendable {
  public let createdFiles: Set<ConfigurationTemplateFile>
}

public struct ConfigurationTemplateWriter {
  private let fileManager: FileManager

  public init(fileManager: FileManager = .default) {
    self.fileManager = fileManager
  }

  public func writeMissingTemplates(paths: ConfigurationPaths) throws -> ConfigurationTemplateWriteResult {
    try fileManager.createDirectory(
      at: paths.configURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )

    var createdFiles = Set<ConfigurationTemplateFile>()
    if !fileManager.fileExists(atPath: paths.configURL.path) {
      try Self.configTemplate.write(to: paths.configURL, atomically: true, encoding: .utf8)
      createdFiles.insert(.config)
    }

    if !fileManager.fileExists(atPath: paths.keymapURL.path) {
      try Self.keymapTemplate.write(to: paths.keymapURL, atomically: true, encoding: .utf8)
      createdFiles.insert(.keymap)
    }

    return ConfigurationTemplateWriteResult(createdFiles: createdFiles)
  }

  public static let configTemplate = """
  [appearance]
  theme_source = "ghostty"
  theme = "gruvbox"
  background_opacity = 0.5
  background_glass = "regular"

  [ghostty]
  config_path = "~/.config/ghostty/config"
  read_user_config = true

  [terminal.profile.global]
  font_family = "Maple Mono"
  font_size = 13
  shell_integration = true

  [terminal.profile.per_pane]
  enabled = true

  [session]
  restore_on_startup = "last_session"
  restore_terminal_scrollback = false
  restore_composer_draft = "crash_only"

  [storage]
  composer_sent_limit = 50
  recent_locations_limit = 100
  github_cache_ttl_minutes = 10
  runtime_log_retention_days = 7

  [notifications]
  macos_enabled = true
  sound_enabled = false
  keep_recent = 200
  dock_badge_enabled = true
  """

  public static let keymapTemplate = """
  [
    {
      "context": "Workspace",
      "bindings": {
        "cmd-p": "command_palette.open",
        "cmd-,": "settings.open"
      }
    },
    {
      "context": "TerminalPane",
      "bindings": {
        "cmd-d": "pane.split_right",
        "cmd-shift-d": "pane.split_down",
        "cmd-k": "terminal.clear",
        "cmd-w": "pane.close"
      }
    },
    {
      "context": "GitPanel",
      "bindings": {
        "cmd-enter": "git.commit",
        "backspace": ["git.discard_selected", { "target": "selection" }]
      }
    }
  ]
  """
}
```

- [ ] **Step 8: Run the template tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-template-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ConfigurationTemplateWriterTests
```

Expected: PASS.

## Task 2: Diagnostics And Config Loader

**Files:**

- Create: `IbudoStorage/Configuration/ConfigurationDiagnostic.swift`
- Create: `IbudoStorage/Configuration/IbudoConfig.swift`
- Create: `IbudoStorage/Configuration/SimpleTomlParser.swift`
- Create: `IbudoStorage/Configuration/IbudoConfigLoader.swift`
- Create: `IbudoTests/Configuration/IbudoConfigLoaderTests.swift`

- [ ] **Step 1: Write failing config loader tests**

```swift
import XCTest

@testable import IbudoStorage

final class IbudoConfigLoaderTests: XCTestCase {
  func testLoadsDefaultConfigWhenFileIsMissing() {
    let result = IbudoConfigLoader().loadConfig(from: URL(fileURLWithPath: "/tmp/missing-\(UUID().uuidString).toml"))

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.state, .defaulted)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testLoadsValidConfigWithDocumentedDefaults() throws {
    let url = try writeConfig(ConfigurationTemplateWriter.configTemplate)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.config.appearance.backgroundOpacity, 0.5)
    XCTAssertEqual(result.config.session.restoreOnStartup, .lastSession)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testIgnoresUnknownSectionsAndKeys() throws {
    let url = try writeConfig("""
    [appearance]
    theme_source = "ghostty"
    theme = "gruvbox"
    background_opacity = 0.5
    background_glass = "regular"
    unknown = "ignored"

    [future]
    enabled = true
    """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertEqual(result.config.appearance.theme, "gruvbox")
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testInvalidKnownValueRejectsConfigAndKeepsFileUntouched() throws {
    let source = """
    [appearance]
    background_opacity = 2.0
    """
    let url = try writeConfig(source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.diagnostics.first?.domain, .config)
    XCTAssertEqual(result.diagnostics.first?.location, "appearance.background_opacity")
    XCTAssertEqual(try String(contentsOf: url), source)
  }

  func testInvalidTomlRejectsConfigAndKeepsFileUntouched() throws {
    let source = "[appearance"
    let url = try writeConfig(source)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.diagnostics.first?.severity, .error)
    XCTAssertEqual(try String(contentsOf: url), source)
  }

  private func writeConfig(_ source: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-config-loader-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("config.toml")
    try source.write(to: url, atomically: true, encoding: .utf8)
    return url
  }
}
```

- [ ] **Step 2: Run the red config loader tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-config-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/IbudoConfigLoaderTests
```

Expected: FAIL because config loader types do not exist.

- [ ] **Step 3: Implement diagnostics and config models**

```swift
import Foundation
import IbudoCore

public struct ConfigurationDiagnostic: Equatable, Sendable {
  public let domain: DiagnosticDomain
  public let severity: DiagnosticSeverity
  public let recovery: RecoveryKind
  public let sourcePath: String
  public let location: String?
  public let summary: String

  public init(
    domain: DiagnosticDomain,
    severity: DiagnosticSeverity,
    recovery: RecoveryKind,
    sourcePath: String,
    location: String?,
    summary: String
  ) {
    self.domain = domain
    self.severity = severity
    self.recovery = recovery
    self.sourcePath = sourcePath
    self.location = location
    self.summary = summary
  }
}
```

```swift
import Foundation

public struct IbudoConfig: Equatable, Sendable {
  public var appearance: Appearance
  public var ghostty: Ghostty
  public var terminal: Terminal
  public var session: Session
  public var storage: Storage
  public var notifications: Notifications

  public static let defaults = IbudoConfig(
    appearance: Appearance(themeSource: .ghostty, theme: "gruvbox", backgroundOpacity: 0.5, backgroundGlass: .regular),
    ghostty: Ghostty(configPath: "~/.config/ghostty/config", readUserConfig: true),
    terminal: Terminal(global: Terminal.Global(fontFamily: "Maple Mono", fontSize: 13, shellIntegration: true), perPane: Terminal.PerPane(enabled: true)),
    session: Session(restoreOnStartup: .lastSession, restoreTerminalScrollback: false, restoreComposerDraft: .crashOnly),
    storage: Storage(composerSentLimit: 50, recentLocationsLimit: 100, githubCacheTTLMinutes: 10, runtimeLogRetentionDays: 7),
    notifications: Notifications(macosEnabled: true, soundEnabled: false, keepRecent: 200, dockBadgeEnabled: true)
  )

  public struct Appearance: Equatable, Sendable {
    public var themeSource: ThemeSource
    public var theme: String
    public var backgroundOpacity: Double
    public var backgroundGlass: BackgroundGlass
  }

  public enum ThemeSource: String, Sendable {
    case ghostty
  }

  public enum BackgroundGlass: String, Sendable {
    case off
    case regular
    case clear
  }

  public struct Ghostty: Equatable, Sendable {
    public var configPath: String
    public var readUserConfig: Bool
  }

  public struct Terminal: Equatable, Sendable {
    public var global: Global
    public var perPane: PerPane

    public struct Global: Equatable, Sendable {
      public var fontFamily: String
      public var fontSize: Double
      public var shellIntegration: Bool
    }

    public struct PerPane: Equatable, Sendable {
      public var enabled: Bool
    }
  }

  public struct Session: Equatable, Sendable {
    public var restoreOnStartup: RestoreOnStartup
    public var restoreTerminalScrollback: Bool
    public var restoreComposerDraft: RestoreComposerDraft
  }

  public enum RestoreOnStartup: String, Sendable {
    case lastSession = "last_session"
    case empty
  }

  public enum RestoreComposerDraft: String, Sendable {
    case never
    case crashOnly = "crash_only"
  }

  public struct Storage: Equatable, Sendable {
    public var composerSentLimit: Int
    public var recentLocationsLimit: Int
    public var githubCacheTTLMinutes: Int
    public var runtimeLogRetentionDays: Int
  }

  public struct Notifications: Equatable, Sendable {
    public var macosEnabled: Bool
    public var soundEnabled: Bool
    public var keepRecent: Int
    public var dockBadgeEnabled: Bool
  }
}
```

- [ ] **Step 4: Implement `SimpleTomlParser`**

```swift
import Foundation

enum SimpleTomlValue: Equatable {
  case string(String)
  case bool(Bool)
  case int(Int)
  case double(Double)
}

enum SimpleTomlParserError: Error, Equatable {
  case invalidSection(String)
  case keyValueOutsideSection(Int)
  case invalidAssignment(Int)
  case invalidValue(String)
}

struct SimpleTomlParser {
  func parse(_ source: String) throws -> [String: SimpleTomlValue] {
    var section: [String] = []
    var values: [String: SimpleTomlValue] = [:]

    for (lineIndex, rawLine) in source.components(separatedBy: .newlines).enumerated() {
      let line = stripComment(from: rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
      if line.isEmpty {
        continue
      }

      if line.hasPrefix("[") || line.hasSuffix("]") {
        guard line.hasPrefix("["), line.hasSuffix("]") else {
          throw SimpleTomlParserError.invalidSection(rawLine)
        }
        let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else {
          throw SimpleTomlParserError.invalidSection(rawLine)
        }
        section = name.split(separator: ".").map(String.init)
        continue
      }

      guard !section.isEmpty else {
        throw SimpleTomlParserError.keyValueOutsideSection(lineIndex + 1)
      }

      let pieces = line.split(separator: "=", maxSplits: 1).map(String.init)
      guard pieces.count == 2 else {
        throw SimpleTomlParserError.invalidAssignment(lineIndex + 1)
      }

      let key = pieces[0].trimmingCharacters(in: .whitespaces)
      let valueSource = pieces[1].trimmingCharacters(in: .whitespaces)
      guard !key.isEmpty else {
        throw SimpleTomlParserError.invalidAssignment(lineIndex + 1)
      }

      values[(section + [key]).joined(separator: ".")] = try parseValue(valueSource)
    }

    return values
  }

  private func stripComment(from line: String) -> String {
    var inString = false
    var escaped = false
    var result = ""

    for character in line {
      if escaped {
        result.append(character)
        escaped = false
        continue
      }
      if character == "\\" {
        result.append(character)
        escaped = true
        continue
      }
      if character == "\"" {
        inString.toggle()
        result.append(character)
        continue
      }
      if character == "#", !inString {
        break
      }
      result.append(character)
    }

    return result
  }

  private func parseValue(_ source: String) throws -> SimpleTomlValue {
    if source.hasPrefix("\""), source.hasSuffix("\""), source.count >= 2 {
      return .string(String(source.dropFirst().dropLast()))
    }
    if source == "true" {
      return .bool(true)
    }
    if source == "false" {
      return .bool(false)
    }
    if let int = Int(source), !source.contains(".") {
      return .int(int)
    }
    if let double = Double(source) {
      return .double(double)
    }
    throw SimpleTomlParserError.invalidValue(source)
  }
}
```

- [ ] **Step 5: Implement `IbudoConfigLoader`**

```swift
import Foundation
import IbudoCore

public enum ConfigurationLoadState: String, Sendable {
  case loaded
  case defaulted
}

public struct IbudoConfigLoadResult: Equatable, Sendable {
  public let config: IbudoConfig
  public let state: ConfigurationLoadState
  public let diagnostics: [ConfigurationDiagnostic]
}

public struct IbudoConfigLoader {
  private let fileManager: FileManager

  public init(fileManager: FileManager = .default) {
    self.fileManager = fileManager
  }

  public func loadConfig(from url: URL) -> IbudoConfigLoadResult {
    guard fileManager.fileExists(atPath: url.path) else {
      return IbudoConfigLoadResult(config: .defaults, state: .defaulted, diagnostics: [])
    }

    do {
      let source = try String(contentsOf: url, encoding: .utf8)
      let values = try SimpleTomlParser().parse(source)
      var config = IbudoConfig.defaults
      try apply(values: values, to: &config)
      return IbudoConfigLoadResult(config: config, state: .loaded, diagnostics: [])
    } catch let error as ConfigValidationError {
      return failure(url: url, location: error.location, summary: error.summary)
    } catch {
      return failure(url: url, location: nil, summary: "Invalid TOML config")
    }
  }

  private func failure(url: URL, location: String?, summary: String) -> IbudoConfigLoadResult {
    IbudoConfigLoadResult(
      config: .defaults,
      state: .defaulted,
      diagnostics: [
        ConfigurationDiagnostic(
          domain: .config,
          severity: .error,
          recovery: .needsUserAction,
          sourcePath: url.path,
          location: location,
          summary: summary
        )
      ]
    )
  }

  private func apply(values: [String: SimpleTomlValue], to config: inout IbudoConfig) throws {
    for (key, value) in values {
      switch key {
      case "appearance.theme_source":
        config.appearance.themeSource = try enumValue(value, key: key, type: IbudoConfig.ThemeSource.self)
      case "appearance.theme":
        config.appearance.theme = try nonEmptyString(value, key: key)
      case "appearance.background_opacity":
        config.appearance.backgroundOpacity = try double(value, key: key, range: 0...1)
      case "appearance.background_glass":
        config.appearance.backgroundGlass = try enumValue(value, key: key, type: IbudoConfig.BackgroundGlass.self)
      case "ghostty.config_path":
        config.ghostty.configPath = try nonEmptyString(value, key: key)
      case "ghostty.read_user_config":
        config.ghostty.readUserConfig = try bool(value, key: key)
      case "terminal.profile.global.font_family":
        config.terminal.global.fontFamily = try nonEmptyString(value, key: key)
      case "terminal.profile.global.font_size":
        config.terminal.global.fontSize = try double(value, key: key, range: 6...48)
      case "terminal.profile.global.shell_integration":
        config.terminal.global.shellIntegration = try bool(value, key: key)
      case "terminal.profile.per_pane.enabled":
        config.terminal.perPane.enabled = try bool(value, key: key)
      case "session.restore_on_startup":
        config.session.restoreOnStartup = try enumValue(value, key: key, type: IbudoConfig.RestoreOnStartup.self)
      case "session.restore_terminal_scrollback":
        config.session.restoreTerminalScrollback = try bool(value, key: key)
      case "session.restore_composer_draft":
        config.session.restoreComposerDraft = try enumValue(value, key: key, type: IbudoConfig.RestoreComposerDraft.self)
      case "storage.composer_sent_limit":
        config.storage.composerSentLimit = try int(value, key: key, range: 0...1000)
      case "storage.recent_locations_limit":
        config.storage.recentLocationsLimit = try int(value, key: key, range: 0...1000)
      case "storage.github_cache_ttl_minutes":
        config.storage.githubCacheTTLMinutes = try int(value, key: key, range: 0...1440)
      case "storage.runtime_log_retention_days":
        config.storage.runtimeLogRetentionDays = try int(value, key: key, range: 0...365)
      case "notifications.macos_enabled":
        config.notifications.macosEnabled = try bool(value, key: key)
      case "notifications.sound_enabled":
        config.notifications.soundEnabled = try bool(value, key: key)
      case "notifications.keep_recent":
        config.notifications.keepRecent = try int(value, key: key, range: 0...5000)
      case "notifications.dock_badge_enabled":
        config.notifications.dockBadgeEnabled = try bool(value, key: key)
      default:
        continue
      }
    }
  }

  private func nonEmptyString(_ value: SimpleTomlValue, key: String) throws -> String {
    guard case .string(let string) = value, !string.isEmpty else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    return string
  }

  private func bool(_ value: SimpleTomlValue, key: String) throws -> Bool {
    guard case .bool(let bool) = value else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    return bool
  }

  private func int(_ value: SimpleTomlValue, key: String, range: ClosedRange<Int>) throws -> Int {
    guard case .int(let int) = value, range.contains(int) else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    return int
  }

  private func double(_ value: SimpleTomlValue, key: String, range: ClosedRange<Double>) throws -> Double {
    let number: Double
    switch value {
    case .double(let double):
      number = double
    case .int(let int):
      number = Double(int)
    default:
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    guard range.contains(number) else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    return number
  }

  private func enumValue<T: RawRepresentable>(_ value: SimpleTomlValue, key: String, type: T.Type) throws -> T where T.RawValue == String {
    guard case .string(let string) = value, let parsed = T(rawValue: string) else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    return parsed
  }
}

private struct ConfigValidationError: Error {
  let location: String
  let summary: String
}
```

- [ ] **Step 6: Run config loader tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-config-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/IbudoConfigLoaderTests
```

Expected: PASS.

## Task 3: JSONC Keymap Loader

**Files:**

- Create: `IbudoStorage/Configuration/IbudoKeymap.swift`
- Create: `IbudoStorage/Configuration/JSONCPreprocessor.swift`
- Create: `IbudoStorage/Configuration/IbudoKeymapLoader.swift`
- Create: `IbudoTests/Configuration/IbudoKeymapLoaderTests.swift`

- [ ] **Step 1: Write failing keymap loader tests**

```swift
import XCTest

@testable import IbudoStorage

final class IbudoKeymapLoaderTests: XCTestCase {
  func testLoadsDefaultKeymapWhenFileIsMissing() {
    let result = IbudoKeymapLoader().loadKeymap(from: URL(fileURLWithPath: "/tmp/missing-\(UUID().uuidString).jsonc"))

    XCTAssertEqual(result.keymap.bindings.count, IbudoKeymap.defaults.bindings.count)
    XCTAssertEqual(result.state, .defaulted)
    XCTAssertTrue(result.diagnostics.isEmpty)
  }

  func testLoadsTemplateKeymap() throws {
    let url = try writeKeymap(ConfigurationTemplateWriter.keymapTemplate)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertTrue(result.keymap.bindings.contains { $0.context == .workspace && $0.shortcut.normalized == "cmd-p" && $0.value.actionID == "command_palette.open" })
  }

  func testJsonCommentsAreAllowed() throws {
    let url = try writeKeymap("""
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

  func testUnknownGroupFieldsAreIgnored() throws {
    let url = try writeKeymap("""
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
    XCTAssertEqual(try String(contentsOf: url), source)
  }

  func testNullBindingDisablesShortcut() throws {
    let url = try writeKeymap("""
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
    let url = try writeKeymap("""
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

    XCTAssertEqual(result.keymap.bindings.first?.value.actionID, "git.discard_selected")
    XCTAssertEqual(result.keymap.bindings.first?.value.payload["target"], .string("selection"))
    XCTAssertEqual(result.keymap.bindings.first?.value.payload["force"], .bool(false))
  }

  func testSameContextDuplicateShortcutKeepsLaterBindingAndWarns() throws {
    let url = try writeKeymap("""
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
    XCTAssertEqual(result.keymap.bindings.first?.value.actionID, "settings.open")
    XCTAssertEqual(result.diagnostics.first?.severity, .warning)
  }

  func testSameShortcutAcrossContextsDoesNotWarn() throws {
    let url = try writeKeymap("""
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
    let url = try writeKeymap("""
    [
      { "context": "Workspace", "bindings": { "cmd": "command_palette.open" } }
    ]
    """)

    let result = IbudoKeymapLoader().loadKeymap(from: url)

    XCTAssertEqual(result.state, .defaulted)
    XCTAssertEqual(result.diagnostics.first?.location, "cmd")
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
```

- [ ] **Step 2: Run the red keymap tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-keymap-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/IbudoKeymapLoaderTests
```

Expected: FAIL because keymap loader types do not exist.

- [ ] **Step 3: Implement keymap models**

```swift
import Foundation

public struct IbudoKeymap: Equatable, Sendable {
  public var bindings: [KeymapBinding]

  public static let defaults = IbudoKeymap(bindings: [
    KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-p"), value: .action("command_palette.open", payload: [:])),
    KeymapBinding(context: .workspace, shortcut: Shortcut("cmd-,"), value: .action("settings.open", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-d"), value: .action("pane.split_right", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-shift-d"), value: .action("pane.split_down", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-k"), value: .action("terminal.clear", payload: [:])),
    KeymapBinding(context: .terminalPane, shortcut: Shortcut("cmd-w"), value: .action("pane.close", payload: [:])),
    KeymapBinding(context: .gitPanel, shortcut: Shortcut("cmd-enter"), value: .action("git.commit", payload: [:])),
    KeymapBinding(context: .gitPanel, shortcut: Shortcut("backspace"), value: .action("git.discard_selected", payload: ["target": .string("selection")]))
  ])
}

public struct KeymapBinding: Equatable, Sendable {
  public let context: KeymapContext
  public let shortcut: Shortcut
  public let value: KeymapBindingValue
}

public enum KeymapContext: String, CaseIterable, Sendable {
  case workspace = "Workspace"
  case workspaceTab = "WorkspaceTab"
  case terminalPane = "TerminalPane"
  case sshPane = "SshPane"
  case filePreviewPane = "FilePreviewPane"
  case changesPane = "ChangesPane"
  case gitPanel = "GitPanel"
  case fileTreePanel = "FileTreePanel"
  case snippetsPanel = "SnippetsPanel"
  case composer = "Composer"
  case settings = "Settings"
  case commandPalette = "CommandPalette"
}

public struct Shortcut: Equatable, Hashable, Sendable {
  public let normalized: String

  public init(_ rawValue: String) {
    normalized = rawValue.lowercased()
  }
}

public enum KeymapBindingValue: Equatable, Sendable {
  case disabled
  case action(String, payload: [String: KeymapPayloadValue])

  public var actionID: String? {
    switch self {
    case .disabled:
      nil
    case .action(let actionID, _):
      actionID
    }
  }

  public var payload: [String: KeymapPayloadValue] {
    switch self {
    case .disabled:
      [:]
    case .action(_, let payload):
      payload
    }
  }
}

public enum KeymapPayloadValue: Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case null
}

public struct IbudoKeymapLoadResult: Equatable, Sendable {
  public let keymap: IbudoKeymap
  public let state: ConfigurationLoadState
  public let diagnostics: [ConfigurationDiagnostic]
}
```

- [ ] **Step 4: Implement JSONC preprocessing**

```swift
import Foundation

struct JSONCPreprocessor {
  func preprocess(_ source: String) -> String {
    var result = ""
    var iterator = Array(source).makeIterator()
    var inString = false
    var escaped = false

    while let character = iterator.next() {
      if escaped {
        result.append(character)
        escaped = false
        continue
      }
      if character == "\\" {
        result.append(character)
        escaped = true
        continue
      }
      if character == "\"" {
        inString.toggle()
        result.append(character)
        continue
      }
      if character == "/", !inString {
        guard let next = iterator.next() else {
          result.append(character)
          break
        }
        if next == "/" {
          while let skipped = iterator.next(), skipped != "\n" {}
          result.append("\n")
          continue
        }
        if next == "*" {
          var previous: Character?
          while let skipped = iterator.next() {
            if previous == "*", skipped == "/" {
              break
            }
            previous = skipped
          }
          continue
        }
        result.append(character)
        result.append(next)
        continue
      }
      result.append(character)
    }

    return result
  }
}
```

- [ ] **Step 5: Implement `IbudoKeymapLoader`**

```swift
import Foundation
import IbudoCore

public struct IbudoKeymapLoader {
  private let fileManager: FileManager

  public init(fileManager: FileManager = .default) {
    self.fileManager = fileManager
  }

  public func loadKeymap(from url: URL) -> IbudoKeymapLoadResult {
    guard fileManager.fileExists(atPath: url.path) else {
      return IbudoKeymapLoadResult(keymap: .defaults, state: .defaulted, diagnostics: [])
    }

    do {
      let source = try String(contentsOf: url, encoding: .utf8)
      let json = JSONCPreprocessor().preprocess(source)
      let data = Data(json.utf8)
      let root = try JSONSerialization.jsonObject(with: data)
      guard let groups = root as? [[String: Any]] else {
        throw KeymapValidationError(location: nil, summary: "Keymap must be a JSON array")
      }
      let parsed = try parse(groups: groups, sourcePath: url.path)
      return IbudoKeymapLoadResult(keymap: parsed.keymap, state: .loaded, diagnostics: parsed.diagnostics)
    } catch let error as KeymapValidationError {
      return failure(url: url, location: error.location, summary: error.summary)
    } catch {
      return failure(url: url, location: nil, summary: "Invalid JSONC keymap")
    }
  }

  private func parse(groups: [[String: Any]], sourcePath: String) throws -> (keymap: IbudoKeymap, diagnostics: [ConfigurationDiagnostic]) {
    var byContextAndShortcut: [String: KeymapBinding] = [:]
    var diagnostics: [ConfigurationDiagnostic] = []

    for group in groups {
      guard let rawContext = group["context"] as? String, let context = KeymapContext(rawValue: rawContext) else {
        throw KeymapValidationError(location: group["context"] as? String, summary: "Unknown keymap context")
      }
      guard let bindings = group["bindings"] as? [String: Any] else {
        throw KeymapValidationError(location: rawContext, summary: "Keymap group must include bindings")
      }

      for (rawShortcut, rawValue) in bindings {
        let shortcut = try parseShortcut(rawShortcut)
        let value = try parseBindingValue(rawValue, shortcut: rawShortcut)
        let key = "\(context.rawValue):\(shortcut.normalized)"
        if let existing = byContextAndShortcut[key] {
          let summary = existing.value == value ? "Duplicate keymap binding" : "Duplicate keymap shortcut"
          diagnostics.append(ConfigurationDiagnostic(domain: .keymap, severity: .warning, recovery: .autoRecovered, sourcePath: sourcePath, location: rawShortcut, summary: summary))
        }
        byContextAndShortcut[key] = KeymapBinding(context: context, shortcut: shortcut, value: value)
      }
    }

    let ordered = byContextAndShortcut.values.sorted {
      if $0.context.rawValue == $1.context.rawValue {
        return $0.shortcut.normalized < $1.shortcut.normalized
      }
      return $0.context.rawValue < $1.context.rawValue
    }
    return (IbudoKeymap(bindings: ordered), diagnostics)
  }

  private func parseShortcut(_ rawShortcut: String) throws -> Shortcut {
    let normalized = rawShortcut.lowercased()
    let parts = normalized.split(separator: "-").map(String.init)
    guard let key = parts.last, !key.isEmpty else {
      throw KeymapValidationError(location: rawShortcut, summary: "Invalid shortcut")
    }
    let modifiers = Set(parts.dropLast())
    let allowedModifiers = Set(["cmd", "command", "ctrl", "control", "shift", "option", "opt", "alt"])
    guard modifiers.isSubset(of: allowedModifiers) else {
      throw KeymapValidationError(location: rawShortcut, summary: "Invalid shortcut modifier")
    }
    let controlKeys = Set(["tab", "return", "enter", "escape", "backspace", "delete", "space", "left", "right", "up", "down"])
    let validKey = key.count == 1 || controlKeys.contains(key)
    guard validKey else {
      throw KeymapValidationError(location: rawShortcut, summary: "Invalid shortcut key")
    }
    guard !modifiers.isEmpty || controlKeys.contains(key) else {
      throw KeymapValidationError(location: rawShortcut, summary: "Shortcut requires a modifier")
    }
    return Shortcut(normalized)
  }

  private func parseBindingValue(_ rawValue: Any, shortcut: String) throws -> KeymapBindingValue {
    if rawValue is NSNull {
      return .disabled
    }
    if let actionID = rawValue as? String, !actionID.isEmpty {
      return .action(actionID, payload: [:])
    }
    if let array = rawValue as? [Any], array.count == 2, let actionID = array[0] as? String, !actionID.isEmpty {
      guard let payloadObject = array[1] as? [String: Any] else {
        throw KeymapValidationError(location: shortcut, summary: "Parameterized binding payload must be an object")
      }
      return .action(actionID, payload: try parsePayload(payloadObject, shortcut: shortcut))
    }
    throw KeymapValidationError(location: shortcut, summary: "Invalid keymap binding")
  }

  private func parsePayload(_ payloadObject: [String: Any], shortcut: String) throws -> [String: KeymapPayloadValue] {
    var payload: [String: KeymapPayloadValue] = [:]
    for (key, value) in payloadObject {
      switch value {
      case let string as String:
        payload[key] = .string(string)
      case let bool as Bool:
        payload[key] = .bool(bool)
      case let number as NSNumber:
        payload[key] = .number(number.doubleValue)
      case _ as NSNull:
        payload[key] = .null
      default:
        throw KeymapValidationError(location: shortcut, summary: "Unsupported keymap payload value")
      }
    }
    return payload
  }

  private func failure(url: URL, location: String?, summary: String) -> IbudoKeymapLoadResult {
    IbudoKeymapLoadResult(
      keymap: .defaults,
      state: .defaulted,
      diagnostics: [
        ConfigurationDiagnostic(domain: .keymap, severity: .error, recovery: .needsUserAction, sourcePath: url.path, location: location, summary: summary)
      ]
    )
  }
}

private struct KeymapValidationError: Error {
  let location: String?
  let summary: String
}
```

- [ ] **Step 6: Run keymap loader tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-keymap-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/IbudoKeymapLoaderTests
```

Expected: PASS.

## Task 4: Bootstrapper And Explicit Reload

**Files:**

- Create: `IbudoStorage/Configuration/ConfigurationBootstrapper.swift`
- Create: `IbudoTests/Configuration/ConfigurationBootstrapperTests.swift`

- [ ] **Step 1: Write failing bootstrapper tests**

```swift
import XCTest

@testable import IbudoStorage

final class ConfigurationBootstrapperTests: XCTestCase {
  func testBootstrapCreatesMissingFilesAndLoadsDefaults() throws {
    let root = temporaryDirectory()
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))

    let result = try bootstrapper.bootstrap()

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.keymap, .defaults)
    XCTAssertEqual(Set(result.createdFiles), [.config, .keymap])
    XCTAssertTrue(result.diagnostics.isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: result.paths.configURL.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: result.paths.keymapURL.path))
  }

  func testBootstrapFallsBackForInvalidFiles() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try "background_opacity =".write(to: paths.configURL, atomically: true, encoding: .utf8)
    try "{".write(to: paths.keymapURL, atomically: true, encoding: .utf8)

    let result = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root)).bootstrap()

    XCTAssertEqual(result.config, .defaults)
    XCTAssertEqual(result.keymap, .defaults)
    XCTAssertEqual(result.diagnostics.map(\\.domain), [.config, .keymap])
  }

  func testReloadKeepsPreviousValidStateWhenReloadIsInvalid() throws {
    let root = temporaryDirectory()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try ConfigurationTemplateWriter.configTemplate.write(to: paths.configURL, atomically: true, encoding: .utf8)
    try ConfigurationTemplateWriter.keymapTemplate.write(to: paths.keymapURL, atomically: true, encoding: .utf8)
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
    let first = try bootstrapper.bootstrap()

    try "background_opacity = 9".write(to: paths.configURL, atomically: true, encoding: .utf8)
    try "{".write(to: paths.keymapURL, atomically: true, encoding: .utf8)
    let reloaded = try bootstrapper.reload(previousValid: first)

    XCTAssertEqual(reloaded.config, first.config)
    XCTAssertEqual(reloaded.keymap, first.keymap)
    XCTAssertEqual(reloaded.diagnostics.count, 2)
  }

  func testLaterValidReloadApplies() throws {
    let root = temporaryDirectory()
    let bootstrapper = ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
    let first = try bootstrapper.bootstrap()

    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
    [appearance]
    background_opacity = 0.5
    """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    let reloaded = try bootstrapper.reload(previousValid: first)

    XCTAssertEqual(reloaded.config.appearance.backgroundOpacity, 0.5)
    XCTAssertTrue(reloaded.diagnostics.isEmpty)
  }

  private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-configuration-bootstrapper-tests-\(UUID().uuidString)", isDirectory: true)
  }
}
```

- [ ] **Step 2: Run red bootstrapper tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-bootstrap-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ConfigurationBootstrapperTests
```

Expected: FAIL because `ConfigurationBootstrapper` does not exist.

- [ ] **Step 3: Implement `ConfigurationBootstrapper`**

```swift
import Foundation

public struct ConfigurationBootstrapResult: Equatable, Sendable {
  public let config: IbudoConfig
  public let keymap: IbudoKeymap
  public let paths: ConfigurationPaths
  public let createdFiles: Set<ConfigurationTemplateFile>
  public let configState: ConfigurationLoadState
  public let keymapState: ConfigurationLoadState
  public let diagnostics: [ConfigurationDiagnostic]
}

public struct ConfigurationBootstrapper {
  private let pathResolver: ConfigurationPathResolver
  private let templateWriter: ConfigurationTemplateWriter
  private let configLoader: IbudoConfigLoader
  private let keymapLoader: IbudoKeymapLoader

  public init(
    pathResolver: ConfigurationPathResolver = .production(),
    templateWriter: ConfigurationTemplateWriter = ConfigurationTemplateWriter(),
    configLoader: IbudoConfigLoader = IbudoConfigLoader(),
    keymapLoader: IbudoKeymapLoader = IbudoKeymapLoader()
  ) {
    self.pathResolver = pathResolver
    self.templateWriter = templateWriter
    self.configLoader = configLoader
    self.keymapLoader = keymapLoader
  }

  public func bootstrap() throws -> ConfigurationBootstrapResult {
    let paths = try pathResolver.paths()
    let templateResult = try templateWriter.writeMissingTemplates(paths: paths)
    let configResult = configLoader.loadConfig(from: paths.configURL)
    let keymapResult = keymapLoader.loadKeymap(from: paths.keymapURL)

    return ConfigurationBootstrapResult(
      config: configResult.config,
      keymap: keymapResult.keymap,
      paths: paths,
      createdFiles: templateResult.createdFiles,
      configState: configResult.state,
      keymapState: keymapResult.state,
      diagnostics: configResult.diagnostics + keymapResult.diagnostics
    )
  }

  public func reload(previousValid: ConfigurationBootstrapResult) throws -> ConfigurationBootstrapResult {
    let paths = try pathResolver.paths()
    let configResult = configLoader.loadConfig(from: paths.configURL)
    let keymapResult = keymapLoader.loadKeymap(from: paths.keymapURL)
    let config = configResult.state == .loaded ? configResult.config : previousValid.config
    let keymap = keymapResult.state == .loaded ? keymapResult.keymap : previousValid.keymap

    return ConfigurationBootstrapResult(
      config: config,
      keymap: keymap,
      paths: paths,
      createdFiles: [],
      configState: configResult.state,
      keymapState: keymapResult.state,
      diagnostics: configResult.diagnostics + keymapResult.diagnostics
    )
  }
}
```

- [ ] **Step 4: Run bootstrapper tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-bootstrap-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ConfigurationBootstrapperTests
```

Expected: PASS.

## Task 5: App Launch Integration And Redacted Logging

**Files:**

- Create: `Ibudo/ConfigurationLaunchBootstrap.swift`
- Modify: `Ibudo/IbudoApp.swift`
- Modify: `IbudoAppShell/Lifecycle/AppLifecycleLogger.swift`
- Create: `IbudoTests/ConfigurationLaunchBootstrapTests.swift`

- [ ] **Step 1: Write failing launch bootstrap tests**

```swift
import XCTest

@testable import Ibudo
@testable import IbudoAppShell
@testable import IbudoStorage

final class ConfigurationLaunchBootstrapTests: XCTestCase {
  func testSummaryDetailDoesNotExposeConfigPaths() throws {
    let root = URL(fileURLWithPath: "/Users/example/.config/ibudo", isDirectory: true)
    let result = ConfigurationBootstrapResult(
      config: .defaults,
      keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: root.appendingPathComponent("config.toml"),
        keymapURL: root.appendingPathComponent("keymap.jsonc")
      ),
      createdFiles: [.config, .keymap],
      configState: .loaded,
      keymapState: .loaded,
      diagnostics: []
    )

    let detail = ConfigurationLaunchBootstrap.summaryDetail(result)

    XCTAssertEqual(detail, "config=loaded keymap=loaded diagnostics=0 created=2")
    XCTAssertFalse(detail.contains("/Users/example"))
    XCTAssertFalse(detail.contains(".config"))
  }

  func testDiagnosticDetailDoesNotExposeConfigPaths() {
    let diagnostic = ConfigurationDiagnostic(
      domain: .config,
      severity: .error,
      recovery: .needsUserAction,
      sourcePath: "/Users/example/.config/ibudo/config.toml",
      location: "appearance.background_opacity",
      summary: "Invalid value"
    )

    let detail = ConfigurationLaunchBootstrap.diagnosticDetail([diagnostic])

    XCTAssertEqual(detail, "config:error=1")
    XCTAssertFalse(detail.contains("/Users/example"))
    XCTAssertFalse(detail.contains("background_opacity"))
  }
}
```

- [ ] **Step 2: Run red launch tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-launch-red CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ConfigurationLaunchBootstrapTests
```

Expected: FAIL because `ConfigurationLaunchBootstrap` and lifecycle cases do not exist.

- [ ] **Step 3: Add lifecycle events**

Modify `IbudoAppShell/Lifecycle/AppLifecycleLogger.swift`:

```swift
public enum LifecycleEvent: Equatable, Sendable {
  case appDidFinishLaunching
  case mainWindowDidClose
  case appWillTerminate
  case configurationBootstrapLoaded(String)
  case configurationBootstrapWarning(String)
  case storageBootstrapOpened(String)
  case storageBootstrapRecovered(String)
  case storageBootstrapFailed(String)
  case warning(String)

  public var message: String {
    switch self {
    case .appDidFinishLaunching:
      "app.did_finish_launching"
    case .mainWindowDidClose:
      "window.main.did_close"
    case .appWillTerminate:
      "app.will_terminate"
    case .configurationBootstrapLoaded(let message):
      "configuration.bootstrap.loaded.\(message)"
    case .configurationBootstrapWarning(let message):
      "configuration.bootstrap.warning.\(message)"
    case .storageBootstrapOpened(let message):
      "storage.bootstrap.opened.\(message)"
    case .storageBootstrapRecovered(let message):
      "storage.bootstrap.recovered.\(message)"
    case .storageBootstrapFailed(let message):
      "storage.bootstrap.failed.\(message)"
    case .warning(let message):
      "warning.\(message)"
    }
  }
}
```

- [ ] **Step 4: Implement `ConfigurationLaunchBootstrap`**

```swift
import Foundation
import IbudoAppShell
import IbudoStorage

enum ConfigurationLaunchBootstrap {
  static func bootstrap(
    bootstrapper: ConfigurationBootstrapper = ConfigurationBootstrapper(),
    recorder: AppLifecycleRecording = AppLifecycleLogger.shared
  ) {
    do {
      let result = try bootstrapper.bootstrap()
      recorder.record(.configurationBootstrapLoaded(summaryDetail(result)))
      if !result.diagnostics.isEmpty {
        recorder.record(.configurationBootstrapWarning(diagnosticDetail(result.diagnostics)))
      }
    } catch {
      recorder.record(.configurationBootstrapWarning(failureDetail(error)))
    }
  }

  static func summaryDetail(_ result: ConfigurationBootstrapResult) -> String {
    [
      "config=\(result.configState.rawValue)",
      "keymap=\(result.keymapState.rawValue)",
      "diagnostics=\(result.diagnostics.count)",
      "created=\(result.createdFiles.count)"
    ].joined(separator: " ")
  }

  static func diagnosticDetail(_ diagnostics: [ConfigurationDiagnostic]) -> String {
    let grouped = Dictionary(grouping: diagnostics) { diagnostic in
      "\(diagnostic.domain.rawValue):\(diagnostic.severity.rawValue)"
    }
    return grouped
      .map { key, values in "\(key)=\(values.count)" }
      .sorted()
      .joined(separator: " ")
  }

  static func failureDetail(_ error: Error) -> String {
    let nsError = error as NSError
    return "error_domain=\(sanitizedToken(nsError.domain)) error_code=\(nsError.code)"
  }

  private static func sanitizedToken(_ value: String) -> String {
    let allowedCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    return String(value.unicodeScalars.map { scalar in
      allowedCharacters.contains(scalar) ? Character(scalar) : "_"
    })
  }
}
```

- [ ] **Step 5: Invoke configuration bootstrap before storage bootstrap**

Modify `Ibudo/IbudoApp.swift`:

```swift
init() {
  ConfigurationLaunchBootstrap.bootstrap()
  StorageLaunchBootstrap.bootstrap()
}
```

- [ ] **Step 6: Run launch bootstrap tests**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-launch-green CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ConfigurationLaunchBootstrapTests
```

Expected: PASS.

## Task 6: Boundary Tests And Full Verification

**Files:**

- Modify: `IbudoTests/Storage/DatabasePathResolverTests.swift` or create a focused boundary test if preferred.
- No production files unless verification exposes an issue.

- [ ] **Step 1: Add a boundary test for forbidden imports**

```swift
import XCTest

final class ConfigurationBoundaryTests: XCTestCase {
  func testIbudoStorageConfigurationFilesDoNotImportUIFrameworks() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let storageRoot = root
      .deletingLastPathComponent()
      .appendingPathComponent("IbudoStorage")
      .appendingPathComponent("Configuration")
    let urls = try FileManager.default.contentsOfDirectory(
      at: storageRoot,
      includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "swift" }

    XCTAssertFalse(urls.isEmpty)
    for url in urls {
      let source = try String(contentsOf: url)
      XCTAssertFalse(source.contains("import SwiftUI"), "\(url.lastPathComponent) imports SwiftUI")
      XCTAssertFalse(source.contains("import AppKit"), "\(url.lastPathComponent) imports AppKit")
    }
  }
}
```

- [ ] **Step 2: Run the full focused configuration suite**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-focused CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -only-testing:IbudoTests/ConfigurationPathResolverTests -only-testing:IbudoTests/ConfigurationTemplateWriterTests -only-testing:IbudoTests/IbudoConfigLoaderTests -only-testing:IbudoTests/IbudoKeymapLoaderTests -only-testing:IbudoTests/ConfigurationBootstrapperTests -only-testing:IbudoTests/ConfigurationLaunchBootstrapTests -only-testing:IbudoTests/ConfigurationBoundaryTests
```

Expected: PASS.

- [ ] **Step 3: Run the full test suite**

Run:

```bash
xcodebuild test -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-full-test CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

- [ ] **Step 4: Run the build**

Run:

```bash
xcodebuild build -project Ibudo.xcodeproj -scheme Ibudo -destination 'platform=macOS,arch=arm64' -derivedDataPath /tmp/ibudo-settings-keymaps-01-build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
```

Expected: PASS.

- [ ] **Step 5: Verify runtime starter file creation**

Run the app from Xcode or with the existing app launch workflow, then verify:

```bash
test -f ~/.config/ibudo/config.toml
test -f ~/.config/ibudo/keymap.jsonc
```

Expected: both commands exit 0. If the user's real files already existed, verify they were not overwritten and rely on temp-root tests for template content evidence.

## Plan Self-Review

- Spec coverage: tasks cover path resolution, starter files, config parsing, keymap parsing, diagnostics, fallback, reload, app launch logging, and UI-framework boundary.
- Deferred scope: watchers, settings UI, command routing, action ID validation, Activity Log writes, Ghostty refresh, and terminal behavior are explicitly not implemented.
- Type consistency: `ConfigurationLoadState`, `ConfigurationDiagnostic`, `IbudoConfig`, `IbudoKeymap`, and `ConfigurationBootstrapResult` are introduced before later tasks use them.
- User repo rule: no commit steps are included.
