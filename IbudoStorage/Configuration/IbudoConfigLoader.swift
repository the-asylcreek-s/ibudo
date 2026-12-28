import Foundation
import IbudoCore

public enum ConfigurationLoadState: String, Sendable {
  case loaded
  case defaulted
}

public struct ConfigurationSourcePresence: Equatable, Sendable {
  private let keys: Set<String>

  public init(_ keys: Set<String> = []) {
    self.keys = keys
  }

  public func contains(_ key: String) -> Bool {
    keys.contains(key)
  }

  public var allKeys: Set<String> {
    keys
  }
}

public struct IbudoConfigLoadResult: Equatable, Sendable {
  public let config: IbudoConfig
  public let state: ConfigurationLoadState
  public let diagnostics: [ConfigurationDiagnostic]
  public let sourcePresence: ConfigurationSourcePresence
  /// Full dotted names of keys the loader ignored, in file order.
  public let unknownKeys: [String]
}

public struct IbudoConfigLoader {
  private let fileManager: FileManager
  private typealias ConfigApplier = @Sendable (SimpleTomlValue, inout IbudoConfig) throws -> Void

  public init(fileManager: FileManager = .default) {
    self.fileManager = fileManager
  }

  public func loadConfig(from url: URL) -> IbudoConfigLoadResult {
    guard fileManager.fileExists(atPath: url.path) else {
      return IbudoConfigLoadResult(
        config: .defaults,
        state: .defaulted,
        diagnostics: [],
        sourcePresence: .init(),
        unknownKeys: []
      )
    }

    do {
      let source = try String(contentsOf: url, encoding: .utf8)
      return loadConfig(source: source, sourceURL: url)
    } catch {
      return failure(url: url, location: nil, summary: "Invalid TOML config")
    }
  }

  public func loadConfig(source: String, sourceURL url: URL) -> IbudoConfigLoadResult {
    do {
      var unknownKeys: [String] = []
      let values = try SimpleTomlParser().parse(source, including: Self.isKnown) {
        unknownKeys.append($0)
      }
      var config = IbudoConfig.defaults
      try apply(values: values, to: &config)
      config.terminal.programs = try Self.programs(in: values)
      let presence = Set(values.keys).union(values.keys.compactMap { Self.legacyAliases[$0] })
      return IbudoConfigLoadResult(
        config: config, state: .loaded, diagnostics: [],
        sourcePresence: ConfigurationSourcePresence(presence), unknownKeys: unknownKeys)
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
      ],
      sourcePresence: .init(),
      unknownKeys: []
    )
  }

  private func apply(values: [String: SimpleTomlValue], to config: inout IbudoConfig) throws {
    // The dictionary is unordered; aliases go first so a new key always wins.
    let isLegacy = { (key: String) in Self.legacyAliases[key] != nil }
    let entries = Array(values)
    let ordered = entries.filter { isLegacy($0.key) } + entries.filter { !isLegacy($0.key) }
    for (key, value) in ordered {
      guard let apply = Self.appliers[key] else {
        continue
      }

      try apply(value, &config)
    }
  }

  /// Legacy key to the key that replaced it.
  private static let legacyAliases: [String: String] = Dictionary(
    uniqueKeysWithValues: ConfigurationSetting.allCases.compactMap { setting in
      setting.legacyKey.map { ($0, setting.rawValue) }
    })

  private static func isKnown(_ key: String) -> Bool {
    appliers[key] != nil || ProgramKey(key) != nil
  }

  /// One key of a `[terminal.programs.<id>]` section.
  private struct ProgramKey {
    enum Field: String {
      case name, command, folder
      case openIn = "open_in"
      case closeOnQuit = "close_on_quit"
    }

    let id: String
    let field: Field

    init?(_ key: String) {
      let parts = key.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 4, parts[0] == "terminal", parts[1] == "programs",
        let field = Field(rawValue: parts[3])
      else { return nil }
      id = parts[2]
      self.field = field
    }
  }

  private static func programs(in values: [String: SimpleTomlValue]) throws -> [TerminalProgram] {
    let ids = Set(values.keys.compactMap { ProgramKey($0)?.id })
    return try ids.map { id in
      let section = "terminal.programs.\(id)"
      guard id.wholeMatch(of: #/[a-z0-9][a-z0-9_-]{0,63}/#) != nil else {
        throw ConfigValidationError(
          location: section,
          summary: "[\(section)] can only use lower case letters, digits, - and _ after programs.")
      }
      func value(_ field: ProgramKey.Field) -> (value: SimpleTomlValue, key: String)? {
        let key = "\(section).\(field.rawValue)"
        return values[key].map { ($0, key) }
      }
      func requiredLine(_ field: ProgramKey.Field) throws -> String {
        guard let (value, key) = value(field) else {
          throw ConfigValidationError(
            location: section, summary: "[\(section)] has no \(field.rawValue)")
        }
        return try line(value, key: key)
      }
      var program = TerminalProgram(
        id: id, name: try requiredLine(.name), command: try requiredLine(.command))
      if let (value, key) = value(.folder) {
        let folder = try line(value, key: key)
        guard folder == "~" || folder.hasPrefix("~/") || folder.hasPrefix("/") else {
          throw ConfigValidationError(
            location: key, summary: "\(key) needs a full path, or one that starts with ~/")
        }
        program.folder = folder
      }
      if let (value, key) = value(.openIn) {
        program.openIn = try enumValue(value, key: key, type: TerminalProgram.Place.self)
      }
      if let (value, key) = value(.closeOnQuit) {
        program.closeOnQuit = try bool(value, key: key)
      }
      return program
    }
    .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
  }

  /// Not blank, and without control characters: a line break in a command would run it early.
  private static func line(_ value: SimpleTomlValue, key: String) throws -> String {
    guard case .string(let string) = value,
      !string.trimmingCharacters(in: .whitespaces).isEmpty,
      !string.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
    else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    return string
  }

  private static let appliers: [String: ConfigApplier] = [
    "appearance.theme_source": { value, config in
      config.appearance.themeSource = try enumValue(
        value, key: "appearance.theme_source", type: IbudoConfig.ThemeSource.self)
    },
    "appearance.theme": { value, config in
      config.appearance.theme = try nonEmptyString(value, key: "appearance.theme")
    },
    "appearance.background_opacity": { value, config in
      config.appearance.backgroundOpacity = try double(
        value, key: "appearance.background_opacity", range: 0...1)
    },
    "appearance.background_glass": { value, config in
      config.appearance.backgroundGlass = try enumValue(
        value, key: "appearance.background_glass", type: IbudoConfig.BackgroundGlass.self)
    },
    "appearance.bottom_bar": { value, config in
      config.appearance.bottomBar = try enumValue(
        value, key: "appearance.bottom_bar", type: IbudoConfig.BottomBar.self)
    },
    "appearance.bottom_bar_faded_opacity": { value, config in
      config.appearance.bottomBarFadedOpacity = try double(
        value, key: "appearance.bottom_bar_faded_opacity",
        range: IbudoConfig.bottomBarFadedOpacityRange)
    },
    "appearance.pane_tabs": { value, config in
      config.appearance.paneTabs = try enumValue(
        value, key: "appearance.pane_tabs", type: IbudoConfig.PaneTabs.self)
    },
    "appearance.unfocused_split_dimming": { value, config in
      config.appearance.unfocusedSplitDimming = try double(
        value, key: "appearance.unfocused_split_dimming",
        range: IbudoConfig.unfocusedSplitDimmingRange)
    },
    "appearance.sidebar_width": { value, config in
      config.appearance.sidebarWidth = try int(
        value, key: "appearance.sidebar_width", range: IbudoConfig.sidebarWidthRange)
    },
    "appearance.bottom_bar_pinned_sidebar": { value, config in
      let raw = try nonEmptyString(value, key: "appearance.bottom_bar_pinned_sidebar")
      config.appearance.bottomBarPinnedSidebar =
        raw == IbudoConfig.bottomBarPinnedSidebarNone
        ? nil
        : try enumValue(value, key: "appearance.bottom_bar_pinned_sidebar", type: PanelModeID.self)
    },
    "appearance.ui_font": { value, config in
      config.appearance.uiFont = try nonEmptyString(value, key: "appearance.ui_font")
    },
    "appearance.ui_font_style": { value, config in
      config.appearance.uiFontStyle = try nonEmptyString(value, key: "appearance.ui_font_style")
    },
    "appearance.ui_font_size": { value, config in
      config.appearance.uiFontSize = try double(
        value, key: "appearance.ui_font_size", range: FontResolver.uiSizeRange)
    },
    "appearance.mono_font": { value, config in
      config.appearance.monoFont = try nonEmptyString(value, key: "appearance.mono_font")
    },
    "appearance.mono_font_size": { value, config in
      config.appearance.monoFontSize = try double(
        value, key: "appearance.mono_font_size", range: FontResolver.monoSizeRange)
    },
    "appearance.mono_font_weight": { value, config in
      config.appearance.monoFontWeight = try int(
        value, key: "appearance.mono_font_weight", range: FontResolver.weightRange)
    },
    "appearance.mono_font_style": { value, config in
      config.appearance.monoFontStyle = try nonEmptyString(value, key: "appearance.mono_font_style")
    },
    "browser.default_search_engine": { value, config in
      config.browser.defaultSearchEngine = try enumValue(
        value, key: "browser.default_search_engine", type: BrowserSearchEngine.self)
    },
    "browser.pull_request_open_destination": { value, config in
      config.browser.pullRequestOpenDestination = try enumValue(
        value,
        key: "browser.pull_request_open_destination",
        type: WebLinkDestination.self
      )
    },
    "browser.terminal_link_destination": { value, config in
      config.browser.terminalLinkDestination = try enumValue(
        value, key: "browser.terminal_link_destination", type: WebLinkDestination.self)
    },
    "files.preview_wrap_lines": { value, config in
      config.files.previewWrapLines = try bool(value, key: "files.preview_wrap_lines")
    },
    "files.preview_markdown": { value, config in
      config.files.previewMarkdown = try enumValue(
        value, key: "files.preview_markdown", type: IbudoConfig.MarkdownPreview.self)
    },
    "files.show_dotfiles": { value, config in
      config.files.showDotfiles = try bool(value, key: "files.show_dotfiles")
    },
    "files.show_noise": { value, config in
      config.files.showNoise = try bool(value, key: "files.show_noise")
    },
    "files.noise": { value, config in
      config.files.noise = try noiseNames(value, key: "files.noise")
    },
    "git.show_author_photos": { value, config in
      config.git.showAuthorPhotos = try bool(value, key: "git.show_author_photos")
    },
    "ghostty.config_path": { value, config in
      config.ghostty.configPath = try nonEmptyString(value, key: "ghostty.config_path")
    },
    "ghostty.read_user_config": { value, config in
      config.ghostty.readUserConfig = try bool(value, key: "ghostty.read_user_config")
    },
    // Legacy aliases: read forward into the appearance fields; a new key wins (see `apply`).
    "terminal.profile.global.font_family": { value, config in
      config.appearance.monoFont = try nonEmptyString(
        value, key: "terminal.profile.global.font_family")
    },
    "terminal.profile.global.font_size": { value, config in
      config.appearance.monoFontSize = try double(
        value, key: "terminal.profile.global.font_size", range: FontResolver.monoSizeRange)
    },
    "terminal.profile.global.shell_integration": { value, config in
      config.terminal.global.shellIntegration = try bool(
        value, key: "terminal.profile.global.shell_integration")
    },
    "terminal.when_last_pane_exits": { value, config in
      config.terminal.whenLastPaneExits = try enumValue(
        value,
        key: "terminal.when_last_pane_exits",
        type: TerminalLastPaneExitPolicy.self
      )
    },
    "terminal.new_pane_position": { value, config in
      config.terminal.newPanePosition = try enumValue(
        value, key: "terminal.new_pane_position", type: NewItemPosition.self)
    },
    "terminal.new_tab_position": { value, config in
      config.terminal.newTabPosition = try enumValue(
        value, key: "terminal.new_tab_position", type: NewItemPosition.self)
    },
    "terminal.nvim_discovery": { value, config in
      config.terminal.nvimDiscovery = try bool(value, key: "terminal.nvim_discovery")
    },
    "terminal.tmux_discovery": { value, config in
      config.terminal.tmuxDiscovery = try bool(value, key: "terminal.tmux_discovery")
    },
    "keymap.leader": { value, config in
      config.keymap.leader = try shortcut(value, key: "keymap.leader")
    },
    "keymap.leader_timeout_ms": { value, config in
      config.keymap.leaderTimeoutMilliseconds = try int(
        value, key: "keymap.leader_timeout_ms", range: 1...5000)
    },
    "keymap.palette_number_hint_delay_ms": { value, config in
      config.keymap.paletteNumberHintDelayMilliseconds = try int(
        value, key: "keymap.palette_number_hint_delay_ms", range: 0...5000)
    },
    "session.restore_on_startup": { value, config in
      config.session.restoreOnStartup = try enumValue(
        value,
        key: "session.restore_on_startup",
        type: IbudoConfig.RestoreOnStartup.self
      )
    },
    "storage.github_cache_ttl_minutes": { value, config in
      config.storage.githubCacheTTLMinutes = try int(
        value, key: "storage.github_cache_ttl_minutes", range: 0...1440)
    },
    "storage.runtime_log_retention_days": { value, config in
      config.storage.runtimeLogRetentionDays = try int(
        value, key: "storage.runtime_log_retention_days", range: 0...365)
    },
    "downloads.directory": { value, config in
      config.downloads.directory = try nonEmptyString(value, key: "downloads.directory")
    },
    "notifications.macos_enabled": { value, config in
      config.notifications.macosEnabled = try bool(value, key: "notifications.macos_enabled")
    },
    "notifications.sound_enabled": { value, config in
      config.notifications.soundEnabled = try bool(value, key: "notifications.sound_enabled")
    },
    "notifications.dock_badge_enabled": { value, config in
      config.notifications.dockBadgeEnabled = try bool(
        value, key: "notifications.dock_badge_enabled")
    },
  ]

  private static func nonEmptyString(_ value: SimpleTomlValue, key: String) throws -> String {
    guard case .string(let string) = value, !string.isEmpty else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    return string
  }

  private static func noiseNames(_ value: SimpleTomlValue, key: String) throws -> [String] {
    guard case .strings(let names) = value else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    guard !names.contains("") else {
      throw ConfigValidationError(location: key, summary: "\(key) cannot contain an empty name")
    }
    guard !names.contains(where: { $0.contains("/") }) else {
      throw ConfigValidationError(location: key, summary: "\(key) takes names, not paths with /")
    }
    var seen: Set<String> = []
    return names.filter { seen.insert($0).inserted }
  }

  private static func bool(_ value: SimpleTomlValue, key: String) throws -> Bool {
    guard case .bool(let bool) = value else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    return bool
  }

  private static func int(_ value: SimpleTomlValue, key: String, range: ClosedRange<Int>) throws
    -> Int
  {
    guard case .int(let int) = value, range.contains(int) else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    return int
  }

  private static func double(_ value: SimpleTomlValue, key: String, range: ClosedRange<Double>)
    throws -> Double
  {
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

  private static func enumValue<T: RawRepresentable>(
    _ value: SimpleTomlValue, key: String, type: T.Type
  ) throws -> T
  where T.RawValue == String {
    guard case .string(let string) = value, let parsed = T(rawValue: string) else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
    return parsed
  }

  private static func shortcut(_ value: SimpleTomlValue, key: String) throws -> Shortcut {
    guard case .string(let string) = value else {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }

    do {
      return try RegularShortcutParser.parse(string)
    } catch {
      throw ConfigValidationError(location: key, summary: "Invalid value for \(key)")
    }
  }
}

private struct ConfigValidationError: Error {
  let location: String
  let summary: String
}

enum RegularShortcutParser {
  static func parse(_ rawShortcut: String) throws -> Shortcut {
    guard let components = Shortcut.components(from: rawShortcut) else {
      throw RegularShortcutValidationError(summary: "Invalid shortcut")
    }

    let modifiers = try components.modifiers.map { modifier in
      guard let canonical = ShortcutModifierName.canonicalModifier(for: modifier) else {
        throw RegularShortcutValidationError(summary: "Invalid shortcut modifier")
      }
      return canonical
    }
    guard Set(modifiers).count == modifiers.count else {
      throw RegularShortcutValidationError(summary: "Duplicate shortcut modifier")
    }

    let canonicalKey = ShortcutKeyName.canonicalKey(for: components.key)
    guard ShortcutKeyName.isSupportedShortcutKey(canonicalKey) else {
      throw RegularShortcutValidationError(summary: "Invalid shortcut key")
    }
    guard !modifiers.isEmpty || !ShortcutKeyName.requiresModifier(canonicalKey) else {
      throw RegularShortcutValidationError(summary: "Shortcut requires a modifier")
    }

    let sortedModifiers = ShortcutModifierName.sorted(modifiers)
    return Shortcut((sortedModifiers + [canonicalKey]).joined(separator: "-"))
  }
}

struct RegularShortcutValidationError: Error {
  let summary: String
}
