import Foundation
import IbudoCore

public enum ConfigurationTemplateFile: String, Hashable, Sendable {
  case config
  case keymap
}

public struct ConfigurationTemplateWriteResult: Equatable, Sendable {
  public let createdFiles: Set<ConfigurationTemplateFile>

  public init(createdFiles: Set<ConfigurationTemplateFile>) {
    self.createdFiles = createdFiles
  }
}

public struct ConfigurationTemplateWriteError: Error, Equatable, Sendable {
  public let result: ConfigurationTemplateWriteResult
  public let failedFiles: Set<ConfigurationTemplateFile>
}

public struct ConfigurationTemplateWriter {
  private let fileManager: FileManager
  private let writeText: (String, URL) throws -> Void

  public init(
    fileManager: FileManager = .default,
    writeText: @escaping (String, URL) throws -> Void = { source, url in
      try source.write(to: url, atomically: true, encoding: .utf8)
    }
  ) {
    self.fileManager = fileManager
    self.writeText = writeText
  }

  public func writeMissingTemplates(paths: ConfigurationPaths) throws
    -> ConfigurationTemplateWriteResult
  {
    var createdFiles = Set<ConfigurationTemplateFile>()
    var failedFiles = Set<ConfigurationTemplateFile>()

    do {
      try fileManager.createDirectory(
        at: paths.configURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
    } catch {
      throw ConfigurationTemplateWriteError(
        result: ConfigurationTemplateWriteResult(createdFiles: []),
        failedFiles: [.config, .keymap]
      )
    }

    if !fileManager.fileExists(atPath: paths.configURL.path) {
      do {
        try writeText(Self.configTemplate, paths.configURL)
        createdFiles.insert(.config)
      } catch {
        failedFiles.insert(.config)
      }
    }

    if !fileManager.fileExists(atPath: paths.keymapURL.path) {
      do {
        try writeText(Self.keymapTemplate, paths.keymapURL)
        createdFiles.insert(.keymap)
      } catch {
        failedFiles.insert(.keymap)
      }
    }

    let result = ConfigurationTemplateWriteResult(createdFiles: createdFiles)
    if !failedFiles.isEmpty {
      throw ConfigurationTemplateWriteError(result: result, failedFiles: failedFiles)
    }

    return result
  }

  public static var configTemplate: String {
    configTemplate(for: .defaults)
  }

  /// Starts empty: the file layers over Ibudo's defaults, so new defaults reach existing files.
  public static var keymapTemplate: String {
    """
    {
      "$schema": \(jsonString(defaultSchemaURL().absoluteString)),
      "keymap": [
        // Bindings here layer over Ibudo's defaults: the same shortcut in the same context
        // replaces a default, and null removes it. See docs/keymaps.md.
        // {
        //   "context": "Workspace",
        //   "bindings": {
        //     "cmd-t": null,
        //     "<leader> w c": "workspace_tab.create"
        //   }
        // }
      ]
    }
    """
  }

  private static func defaultSchemaURL() -> URL {
    Bundle.main.url(forResource: "keymap.schema", withExtension: "json", subdirectory: "schemas")
      ?? URL(
        fileURLWithPath: "/Applications/Ibudo.app/Contents/Resources/schemas/keymap.schema.json")
  }

  static func configTemplate(for config: IbudoConfig) -> String {
    // Nothing is picked by default, so a new file carries no theme.
    let themeLine = config.appearance.theme.map { "\ntheme = \(tomlString($0))" } ?? ""
    return """
    [appearance]
    theme_source = \(tomlString(config.appearance.themeSource.rawValue))\(themeLine)
    background_opacity = \(number(config.appearance.backgroundOpacity))
    background_glass = \(tomlString(config.appearance.backgroundGlass.rawValue))
    sidebar_width = \(config.appearance.sidebarWidth)
    bottom_bar = \(tomlString(config.appearance.bottomBar.rawValue))
    pane_tabs = \(tomlString(config.appearance.paneTabs.rawValue))
    unfocused_split_dimming = \(number(config.appearance.unfocusedSplitDimming))
    floating_pane_blur = \(number(config.appearance.floatingPaneBlur))
    floating_pane_shadow = \(number(config.appearance.floatingPaneShadow))
    bottom_bar_pinned_sidebar = \(tomlString(config.appearance.bottomBarPinnedSidebar?.rawValue ?? IbudoConfig.bottomBarPinnedSidebarNone))
    bottom_bar_faded_opacity = \(number(config.appearance.bottomBarFadedOpacity))

    [browser]
    default_search_engine = \(tomlString(config.browser.defaultSearchEngine.rawValue))
    pull_request_open_destination = \(tomlString(config.browser.pullRequestOpenDestination.rawValue))
    terminal_link_destination = \(tomlString(config.browser.terminalLinkDestination.rawValue))

    [files]
    preview_wrap_lines = \(config.files.previewWrapLines)
    preview_markdown = \(tomlString(config.files.previewMarkdown.rawValue))
    show_dotfiles = \(config.files.showDotfiles)
    show_noise = \(config.files.showNoise)

    [git]
    show_author_photos = \(config.git.showAuthorPhotos)

    [ghostty]
    config_path = \(tomlString(config.ghostty.configPath))
    read_user_config = \(config.ghostty.readUserConfig)

    [terminal]
    when_last_pane_exits = \(tomlString(config.terminal.whenLastPaneExits.rawValue))
    new_pane_position = \(tomlString(config.terminal.newPanePosition.rawValue))
    new_tab_position = \(tomlString(config.terminal.newTabPosition.rawValue))
    pane_resize_step = \(config.terminal.paneResizeStep)
    nvim_discovery = \(config.terminal.nvimDiscovery)
    tmux_discovery = \(config.terminal.tmuxDiscovery)

    [keymap]
    leader = \(tomlString(config.keymap.leader.normalized))
    leader_timeout_ms = \(config.keymap.leaderTimeoutMilliseconds)
    palette_number_hint_delay_ms = \(config.keymap.paletteNumberHintDelayMilliseconds)

    [session]
    restore_on_startup = \(tomlString(config.session.restoreOnStartup.rawValue))

    [storage]
    github_cache_ttl_minutes = \(config.storage.githubCacheTTLMinutes)
    runtime_log_retention_days = \(config.storage.runtimeLogRetentionDays)

    [notifications]
    macos_enabled = \(config.notifications.macosEnabled)
    sound_enabled = \(config.notifications.soundEnabled)
    dock_badge_enabled = \(config.notifications.dockBadgeEnabled)
    """
  }

  static func keymapTemplate(for keymap: IbudoKeymap, schemaURL: URL? = nil) -> String {
    let schemaURL = schemaURL ?? defaultSchemaURL()
    var contexts: [(KeymapContext, [String])] = []
    func add(_ context: KeymapContext, _ line: String) {
      if let index = contexts.firstIndex(where: { $0.0 == context }) {
        contexts[index].1.append(line)
      } else {
        contexts.append((context, [line]))
      }
    }

    for entry in keymap.bindingEntries {
      add(entry.context, "\(jsonString(triggerKey(entry))): \(bindingValue(entry.value))")
    }
    for group in keymap.leaderGroups {
      let key = "<leader> " + group.sequence.keys.joined(separator: " ")
      add(group.context, "\(jsonString(key)): { \"group\": \(jsonString(group.name)) }")
    }

    let groups = contexts.map { context, lines in
      let renderedBindings = lines.enumerated().map { index, line in
        "      \(line)\(index == lines.count - 1 ? "" : ",")"
      }

      return """
          {
            "context": \(jsonString(context.rawValue)),
            "bindings": {
        \(renderedBindings.joined(separator: "\n"))
            }
          }
        """
    }

    let array = """
      [
      \(groups.enumerated().map { index, group in
        index == groups.count - 1 ? group : "\(group),"
      }.joined(separator: "\n"))
      ]
      """
    return """
      {
        "$schema": \(jsonString(schemaURL.absoluteString)),
        "keymap": \(array.replacingOccurrences(of: "\n", with: "\n  "))
      }
      """
  }

  static func triggerKey(_ entry: KeymapBindingEntry) -> String {
    switch entry.trigger {
    case .shortcut(let shortcut): shortcut.normalized
    case .leaderSequence(let sequence): "<leader> " + sequence.keys.joined(separator: " ")
    }
  }

  static func bindingValue(_ value: KeymapBindingValue) -> String {
    switch value {
    case .disabled:
      return "null"
    case .action(let actionID, let payload) where payload.isEmpty:
      return jsonString(actionID.rawValue)
    case .action(let actionID, let payload):
      return "[\(jsonString(actionID.rawValue)), \(payloadObject(payload))]"
    }
  }

  private static func payloadObject(_ payload: [String: ActionPayload]) -> String {
    let fields = payload.keys.sorted().map { key in
      "\(jsonString(key)): \(payloadValue(payload[key]!))"
    }
    return "{ \(fields.joined(separator: ", ")) }"
  }

  private static func payloadValue(_ value: ActionPayload) -> String {
    switch value {
    case .string(let string):
      return jsonString(string)
    case .number(let double):
      return number(double)
    case .bool(let bool):
      return "\(bool)"
    case .null:
      return "null"
    }
  }

  private static func tomlString(_ value: String) -> String {
    jsonString(value)
  }

  static func jsonString(_ value: String) -> String {
    guard
      let data = try? JSONSerialization.data(
        withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
    else { preconditionFailure("A string always encodes as a JSON fragment") }
    return String(decoding: data, as: UTF8.self)
  }

  private static func number(_ value: Double) -> String {
    Int(exactly: value).map(String.init) ?? "\(value)"
  }
}
