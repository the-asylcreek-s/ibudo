import Foundation
import IbudoCore

public enum ConfigurationSettingCategory: String, CaseIterable, Sendable {
  case general = "General"
  case appearance = "Appearance"
  case terminal = "Terminal"
  case filesAndGit = "Files & Git"
  case keybindings = "Keybindings"
}

public enum ConfigurationSettingApplyTiming: Sendable {
  case live
  case terminalReload
  /// The server reads these when a terminal or SSH helper starts; open ones keep the old value.
  case newTerminals
  case restart
  case nextLaunch
}

public enum ConfigurationSettingControlKind: Equatable, Sendable {
  case text
  case toggle
  case number
  /// A slider over `range`, shown as a percentage.
  case opacity(ClosedRange<Double>)
  case choice([String])
  /// A distance in points, picked from a list.
  case points([Int])
  /// A folder path, chosen with a folder panel and shown read-only.
  case folder
  /// A list of names, drafted as the TOML array text the file holds.
  case names
}

public enum ConfigurationSetting: String, CaseIterable, Identifiable, Sendable {
  case backgroundOpacity = "appearance.background_opacity"
  case backgroundGlass = "appearance.background_glass"
  case bottomBar = "appearance.bottom_bar"
  case bottomBarPinnedSidebar = "appearance.bottom_bar_pinned_sidebar"
  case bottomBarFadedOpacity = "appearance.bottom_bar_faded_opacity"
  case paneTabs = "appearance.pane_tabs"
  case unfocusedSplitDimming = "appearance.unfocused_split_dimming"
  case floatingPaneBlur = "appearance.floating_pane_blur"
  case floatingPaneShadow = "appearance.floating_pane_shadow"
  case sidebarWidth = "appearance.sidebar_width"
  case uiFont = "appearance.ui_font"
  case uiFontStyle = "appearance.ui_font_style"
  case uiFontSize = "appearance.ui_font_size"
  case monoFont = "appearance.mono_font"
  case monoFontStyle = "appearance.mono_font_style"
  case monoFontSize = "appearance.mono_font_size"
  case monoFontWeight = "appearance.mono_font_weight"
  case ghosttyConfigPath = "ghostty.config_path"
  case ghosttyReadUserConfig = "ghostty.read_user_config"
  case shellIntegration = "terminal.profile.global.shell_integration"
  case lastPaneExit = "terminal.when_last_pane_exits"
  case newPanePosition = "terminal.new_pane_position"
  case newTabPosition = "terminal.new_tab_position"
  case paneResizeStep = "terminal.pane_resize_step"
  case nvimDiscovery = "terminal.nvim_discovery"
  case tmuxDiscovery = "terminal.tmux_discovery"
  case searchEngine = "browser.default_search_engine"
  case pullRequestDestination = "browser.pull_request_open_destination"
  case terminalLinkDestination = "browser.terminal_link_destination"
  case showDotfiles = "files.show_dotfiles"
  case showNoise = "files.show_noise"
  case noise = "files.noise"
  case previewWrapLines = "files.preview_wrap_lines"
  case previewMarkdown = "files.preview_markdown"
  case showAuthorPhotos = "git.show_author_photos"
  case notificationsEnabled = "notifications.macos_enabled"
  case notificationSound = "notifications.sound_enabled"
  case dockBadge = "notifications.dock_badge_enabled"
  case leader = "keymap.leader"
  case leaderTimeout = "keymap.leader_timeout_ms"
  case paletteNumberHintDelay = "keymap.palette_number_hint_delay_ms"
  case restoreOnStartup = "session.restore_on_startup"
  case githubCacheTTL = "storage.github_cache_ttl_minutes"
  case runtimeLogRetention = "storage.runtime_log_retention_days"
  case downloadsDirectory = "downloads.directory"

  public var id: String { rawValue }

  public var category: ConfigurationSettingCategory {
    switch self {
    case .backgroundOpacity, .backgroundGlass, .bottomBar, .bottomBarPinnedSidebar,
      .bottomBarFadedOpacity, .paneTabs, .unfocusedSplitDimming, .floatingPaneBlur,
      .floatingPaneShadow, .uiFont, .uiFontStyle, .uiFontSize, .monoFont, .monoFontStyle,
      .monoFontSize, .monoFontWeight, .sidebarWidth:
      .appearance
    case .ghosttyConfigPath, .ghosttyReadUserConfig, .shellIntegration, .lastPaneExit,
      .newPanePosition, .newTabPosition, .paneResizeStep, .nvimDiscovery, .tmuxDiscovery:
      .terminal
    case .showDotfiles, .showNoise, .noise, .previewWrapLines, .previewMarkdown, .showAuthorPhotos:
      .filesAndGit
    case .leader, .leaderTimeout, .paletteNumberHintDelay: .keybindings
    case .restoreOnStartup, .notificationsEnabled, .notificationSound, .dockBadge, .searchEngine,
      .pullRequestDestination, .terminalLinkDestination, .downloadsDirectory, .githubCacheTTL,
      .runtimeLogRetention:
      .general
    }
  }

  public var label: String {
    switch self {
    case .backgroundOpacity: "Background opacity"
    case .backgroundGlass: "Background glass"
    case .bottomBar: "Bottom bar"
    case .bottomBarPinnedSidebar: "Pinned sidebar"
    case .bottomBarFadedOpacity: "Faded bar opacity"
    case .paneTabs: "Pane tabs"
    case .unfocusedSplitDimming: "Dim unfocused splits"
    case .floatingPaneBlur: "Floating pane blur"
    case .floatingPaneShadow: "Floating pane shadow"
    case .ghosttyConfigPath: "Ghostty config path"
    case .ghosttyReadUserConfig: "Read Ghostty user config"
    case .uiFont: "Interface font"
    case .uiFontStyle: "Interface font style"
    case .uiFontSize: "Interface font size"
    case .monoFont: "Monospace font"
    case .monoFontStyle: "Monospace font style"
    case .monoFontSize: "Monospace font size"
    case .monoFontWeight: "Monospace font weight"
    case .shellIntegration: "Shell integration"
    case .lastPaneExit: "When the last pane exits"
    case .newPanePosition: "New pane opens"
    case .newTabPosition: "New workspace tab opens"
    case .paneResizeStep: "Resize panes by"
    case .searchEngine: "Default search engine"
    case .pullRequestDestination: "Open pull requests in"
    case .leader: "Leader key"
    case .leaderTimeout: "Leader hint delay"
    case .paletteNumberHintDelay: "Palette number hint delay"
    case .restoreOnStartup: "Restore on startup"
    case .githubCacheTTL: "Keep GitHub results for"
    case .runtimeLogRetention: "Keep runtime logs for"
    case .downloadsDirectory: "Downloads folder"
    case .sidebarWidth: "Sidebar width"
    case .showDotfiles: "Show dotfiles"
    case .showNoise: "Show noise"
    case .noise: "Noise names"
    case .previewWrapLines: "Wrap lines"
    case .previewMarkdown: "Open Markdown as"
    case .showAuthorPhotos: "Show author photos"
    case .terminalLinkDestination: "Open terminal links in"
    case .notificationsEnabled: "macOS notifications"
    case .notificationSound: "Play a sound"
    case .dockBadge: "Count on the Dock icon"
    case .nvimDiscovery: "Detect Neovim"
    case .tmuxDiscovery: "Detect tmux"
    }
  }

  /// The number one arrow key press away: the next multiple of the setting's step, within its
  /// limits. Nil for a setting whose field takes no arrow keys.
  public func stepped(_ value: Int, up: Bool) -> Int? {
    let range: ClosedRange<Int>
    let step: Int
    switch self {
    case .leaderTimeout: (range, step) = (IbudoConfig.leaderTimeoutRange, 50)
    case .paletteNumberHintDelay: (range, step) = (IbudoConfig.paletteNumberHintDelayRange, 50)
    case .githubCacheTTL: (range, step) = (IbudoConfig.githubCacheTTLRange, 5)
    case .runtimeLogRetention: (range, step) = (IbudoConfig.runtimeLogRetentionRange, 1)
    case .sidebarWidth: (range, step) = (IbudoConfig.sidebarWidthRange, 10)
    default: return nil
    }
    let start = min(max(value, range.lowerBound), range.upperBound)
    let next = up ? (start / step + 1) * step : (start - 1) / step * step
    return min(max(next, range.lowerBound), range.upperBound)
  }

  /// What the number counts, shown after it.
  public func unit(for value: String) -> String? {
    let isOne = value == "1"
    return switch self {
    case .leaderTimeout, .paletteNumberHintDelay: "ms"
    case .githubCacheTTL: isOne ? "minute" : "minutes"
    case .runtimeLogRetention: isOne ? "day" : "days"
    case .sidebarWidth: isOne ? "point" : "points"
    default: nil
    }
  }

  public var help: String {
    switch self {
    case .backgroundOpacity: "Adjust window background opacity."
    case .backgroundGlass: "Choose the window background glass effect."
    case .bottomBar: "Docked keeps the bar below the panes. Floating puts glass controls over them."
    case .bottomBarPinnedSidebar:
      "The sidebar button that stays beside the floating button when it is collapsed."
    case .bottomBarFadedOpacity:
      "How visible the floating bar's side groups stay while the pointer is away. 0 hides them."
    case .paneTabs:
      "Classic underlines the selected tab. Glass fits the tabs to the pane header and marks the focused pane's tab with glass."
    case .unfocusedSplitDimming:
      "How much every split except the focused one fades. 0 turns dimming off."
    case .floatingPaneBlur: "How much the window behind the floating pane blurs. 0 turns blur off."
    case .floatingPaneShadow:
      "How dark the shadow around the floating pane is. Light themes use a softer one. 0 removes it."
    case .ghosttyConfigPath: "The user-authored Ghostty configuration file."
    case .ghosttyReadUserConfig: "Inherit terminal appearance from Ghostty configuration."
    case .uiFont: "Font for the app interface. Unset uses the system font."
    case .uiFontStyle:
      "Faces of the interface font. Heavier text, like titles, keeps its weight and only follows italic."
    case .uiFontSize: "Base interface font size in points; the interface scales with it."
    case .monoFont, .monoFontSize:
      "Font for terminals and code. Unset follows Ghostty, then the system monospaced font."
    case .monoFontStyle:
      "Faces of the monospace font. On variable fonts the weight setting overrides the weight of the face."
    case .monoFontWeight:
      "Variable fonts only (e.g. Maple Mono); static fonts keep their default weight in the terminal."
    case .shellIntegration:
      "Override shell integration. Reload cannot rerun an existing shell's startup scripts."
    case .lastPaneExit: "Choose what happens when a workspace's final terminal exits."
    case .newPanePosition: "Right after the focused pane, or at the end of its split."
    case .newTabPosition: "Right after the current workspace tab, or at the end."
    case .paneResizeStep: "How far one press of a Resize Pane keybinding moves the border."
    case .searchEngine: "Search provider used for browser search input."
    case .pullRequestDestination: "Choose the browser used to open GitHub pull requests."
    case .leader: "Starts a leader keybinding, which is this key and then one or two more."
    case .leaderTimeout:
      "Milliseconds after the leader before next-key hints appear. The sequence waits for a key or Esc."
    case .paletteNumberHintDelay:
      "How many milliseconds to hold ⌘ in the command palette before row numbers appear. 0 shows them immediately."
    case .restoreOnStartup: "Choose whether the next launch restores the last session."
    case .githubCacheTTL:
      "How long the GitHub cache counts as fresh. The pull request list always reads again. Changes need a restart."
    case .runtimeLogRetention: "Runtime log retention, in days. Changes apply on the next launch."
    case .downloadsDirectory:
      "Where downloads from remote file previews are saved."
    case .sidebarWidth:
      "Width in points when the app opens. Dragging the edge changes it until you quit."
    case .showDotfiles: "Start with names that begin with a dot visible."
    case .showNoise: "Start with the names below visible."
    case .noise:
      "Files and folders with these exact names are left out of the Files panel and file search."
    case .previewWrapLines: "Wrap long lines in new previews."
    case .previewMarkdown: "How Markdown files look when a preview opens."
    case .showAuthorPhotos: "Show GitHub photos beside commits."
    case .terminalLinkDestination: "Where web links clicked in a terminal open."
    case .notificationsEnabled:
      "Tell you about panes, Git, transfers and servers through macOS while ibùdó isn't in front. When off, they wait in the bell."
    case .notificationSound:
      "Play a sound when a pane you can't see needs you or finishes, whether the bell or macOS tells you."
    case .dockBadge: "Show the bell's number on the Dock icon: what needs you or has finished."
    case .nvimDiscovery: "Find Neovim running in a pane without any setup."
    case .tmuxDiscovery: "Find tmux running in a pane. Also needed for Neovim inside tmux."
    }
  }

  public var applyTiming: ConfigurationSettingApplyTiming {
    switch self {
    case .backgroundOpacity, .backgroundGlass, .bottomBar, .bottomBarPinnedSidebar,
      .bottomBarFadedOpacity, .paneTabs, .unfocusedSplitDimming, .floatingPaneBlur,
      .floatingPaneShadow, .downloadsDirectory,
      .uiFont, .uiFontStyle, .uiFontSize, .newPanePosition, .newTabPosition, .paneResizeStep,
      .leader, .leaderTimeout, .paletteNumberHintDelay, .searchEngine, .pullRequestDestination,
      .lastPaneExit, .sidebarWidth, .terminalLinkDestination, .showDotfiles, .showNoise, .noise,
      .previewWrapLines, .previewMarkdown, .showAuthorPhotos, .notificationsEnabled,
      .notificationSound, .dockBadge:
      .live
    case .ghosttyConfigPath, .ghosttyReadUserConfig, .monoFont, .monoFontStyle, .monoFontSize,
      .monoFontWeight, .shellIntegration:
      .terminalReload
    case .nvimDiscovery, .tmuxDiscovery: .newTerminals
    case .restoreOnStartup, .runtimeLogRetention: .nextLaunch
    default: .restart
    }
  }

  public var allowsRemoval: Bool {
    switch self {
    case .uiFont, .uiFontStyle, .uiFontSize, .monoFont, .monoFontStyle, .monoFontSize,
      .monoFontWeight, .shellIntegration, .downloadsDirectory, .noise:
      true
    default: false
    }
  }

  /// The key this setting replaced. The loader still reads it; the editor strips it on set and reset.
  public var legacyKey: String? {
    switch self {
    case .monoFont: "terminal.profile.global.font_family"
    case .monoFontSize: "terminal.profile.global.font_size"
    default: nil
    }
  }

  /// The style that belongs to a family setting; a new family clears it, because a face name of the
  /// old family would not resolve (Ghostty falls back to its built-in font).
  public var styleCompanion: ConfigurationSetting? {
    switch self {
    case .monoFont: .monoFontStyle
    case .uiFont: .uiFontStyle
    default: nil
    }
  }

  /// Typography rows are pop-ups whose first item is the unset default.
  public var isTypography: Bool {
    switch self {
    case .uiFont, .uiFontStyle, .uiFontSize, .monoFont, .monoFontStyle, .monoFontSize,
      .monoFontWeight:
      true
    default: false
    }
  }

  public var controlKind: ConfigurationSettingControlKind {
    switch self {
    case .backgroundOpacity, .floatingPaneBlur, .floatingPaneShadow: .opacity(0...1)
    case .bottomBarFadedOpacity: .opacity(IbudoConfig.bottomBarFadedOpacityRange)
    case .unfocusedSplitDimming: .opacity(IbudoConfig.unfocusedSplitDimmingRange)
    case .backgroundGlass:
      .choice([IbudoConfig.BackgroundGlass.off, .regular, .clear].map(\.rawValue))
    case .bottomBar: .choice([IbudoConfig.BottomBar.docked, .floating].map(\.rawValue))
    case .paneTabs: .choice([IbudoConfig.PaneTabs.classic, .glass].map(\.rawValue))
    case .bottomBarPinnedSidebar:
      .choice(PanelModeID.allCases.map(\.rawValue) + [IbudoConfig.bottomBarPinnedSidebarNone])
    case .ghosttyReadUserConfig, .shellIntegration, .nvimDiscovery, .tmuxDiscovery, .showDotfiles,
      .showNoise, .previewWrapLines, .showAuthorPhotos, .notificationsEnabled, .notificationSound,
      .dockBadge:
      .toggle
    case .uiFontSize, .monoFontSize, .monoFontWeight, .leaderTimeout, .paletteNumberHintDelay,
      .githubCacheTTL, .runtimeLogRetention, .sidebarWidth:
      .number
    case .lastPaneExit:
      .choice([TerminalLastPaneExitPolicy.newTerminal, .closeWorkspaceTab].map(\.rawValue))
    case .newPanePosition, .newTabPosition:
      .choice([NewItemPosition.end, .afterCurrent].map(\.rawValue))
    case .paneResizeStep: .points(PaneResizeStep.choices)
    case .searchEngine: .choice(BrowserSearchEngine.allCases.map(\.rawValue))
    case .pullRequestDestination, .terminalLinkDestination:
      .choice(WebLinkDestination.allCases.map(\.rawValue))
    case .previewMarkdown:
      .choice([IbudoConfig.MarkdownPreview.source, .rendered].map(\.rawValue))
    case .restoreOnStartup:
      .choice([IbudoConfig.RestoreOnStartup.lastSession, .empty].map(\.rawValue))
    case .downloadsDirectory: .folder
    case .noise: .names
    default: .text
    }
  }

  /// An unquoted value suitable for a field draft, not a measured Ghostty value.
  public func value(in config: IbudoConfig) -> String {
    switch self {
    case .backgroundOpacity: String(config.appearance.backgroundOpacity)
    case .backgroundGlass: config.appearance.backgroundGlass.rawValue
    case .bottomBar: config.appearance.bottomBar.rawValue
    case .paneTabs: config.appearance.paneTabs.rawValue
    case .unfocusedSplitDimming: String(config.appearance.unfocusedSplitDimming)
    case .floatingPaneBlur: String(config.appearance.floatingPaneBlur)
    case .floatingPaneShadow: String(config.appearance.floatingPaneShadow)
    case .bottomBarPinnedSidebar:
      config.appearance.bottomBarPinnedSidebar?.rawValue ?? IbudoConfig.bottomBarPinnedSidebarNone
    case .bottomBarFadedOpacity: String(config.appearance.bottomBarFadedOpacity)
    case .ghosttyConfigPath: config.ghostty.configPath
    case .ghosttyReadUserConfig: String(config.ghostty.readUserConfig)
    case .uiFont: config.appearance.uiFont ?? ""
    case .uiFontStyle: config.appearance.uiFontStyle ?? ""
    case .uiFontSize: String(config.appearance.uiFontSize)
    case .monoFont: config.appearance.monoFont ?? ""
    case .monoFontStyle: config.appearance.monoFontStyle ?? ""
    case .monoFontSize: config.appearance.monoFontSize.map { String($0) } ?? ""
    case .monoFontWeight: config.appearance.monoFontWeight.map { String($0) } ?? ""
    case .shellIntegration: String(config.terminal.global.shellIntegration)
    case .lastPaneExit: config.terminal.whenLastPaneExits.rawValue
    case .newPanePosition: config.terminal.newPanePosition.rawValue
    case .newTabPosition: config.terminal.newTabPosition.rawValue
    case .paneResizeStep: String(config.terminal.paneResizeStep)
    case .searchEngine: config.browser.defaultSearchEngine.rawValue
    case .pullRequestDestination: config.browser.pullRequestOpenDestination.rawValue
    case .leader: config.keymap.leader.normalized
    case .leaderTimeout: String(config.keymap.leaderTimeoutMilliseconds)
    case .paletteNumberHintDelay: String(config.keymap.paletteNumberHintDelayMilliseconds)
    case .restoreOnStartup: config.session.restoreOnStartup.rawValue
    case .githubCacheTTL: String(config.storage.githubCacheTTLMinutes)
    case .runtimeLogRetention: String(config.storage.runtimeLogRetentionDays)
    case .downloadsDirectory: config.downloads.directory ?? ""
    case .sidebarWidth: String(config.appearance.sidebarWidth)
    case .showDotfiles: String(config.files.showDotfiles)
    case .showNoise: String(config.files.showNoise)
    case .noise: Self.namesText(config.files.noise)
    case .previewWrapLines: String(config.files.previewWrapLines)
    case .previewMarkdown: config.files.previewMarkdown.rawValue
    case .showAuthorPhotos: String(config.git.showAuthorPhotos)
    case .terminalLinkDestination: config.browser.terminalLinkDestination.rawValue
    case .notificationsEnabled: String(config.notifications.macosEnabled)
    case .notificationSound: String(config.notifications.soundEnabled)
    case .dockBadge: String(config.notifications.dockBadgeEnabled)
    case .nvimDiscovery: String(config.terminal.nvimDiscovery)
    case .tmuxDiscovery: String(config.terminal.tmuxDiscovery)
    }
  }

  public func tomlValue(_ value: String) -> String {
    switch controlKind {
    case .text, .choice, .folder: return Self.tomlString(value)
    default: return value.trimmingCharacters(in: .whitespaces)
    }
  }

  static func tomlString(_ value: String) -> String {
    "\""
      + value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
      .replacingOccurrences(of: "\n", with: "\\n")
      .replacingOccurrences(of: "\t", with: "\\t") + "\""
  }

  public static func namesText(_ names: [String]) -> String {
    "[" + names.map(tomlString).joined(separator: ", ") + "]"
  }

  /// The names in a `.names` draft.
  public static func names(in text: String) -> [String] {
    let values = try? SimpleTomlParser().parse("names = \(text)")
    guard case .strings(let names)? = values?["names"] else { return [] }
    return names
  }

  /// Why `value` can't be saved, or nil.
  public func validationMessage(_ value: String) -> String? {
    switch self {
    case .downloadsDirectory:
      // A relative folder would resolve against the process's cwd. Checked untrimmed: the value is
      // stored as given, so " /tmp" must fail here, not at download.
      value == "~" || value.hasPrefix("~/") || value.hasPrefix("/")
        ? nil : "Use a full path, like ~/Downloads."
    case .noise:
      Self.names(in: value).contains { $0.contains("/") } ? "Use a name, not a path." : nil
    default: nil
    }
  }

  /// A chosen folder as stored: `~/…` under the home folder, otherwise the absolute path.
  public static func storedFolderPath(_ path: String) -> String {
    NSString(string: path).abbreviatingWithTildeInPath
  }
}
