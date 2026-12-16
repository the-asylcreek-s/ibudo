import Foundation
import IbudoCore

public struct IbudoConfig: Equatable, Sendable {
  public var appearance: Appearance
  public var browser: Browser
  public var ghostty: Ghostty
  public var terminal: Terminal
  public var keymap: Keymap
  public var session: Session
  public var storage: Storage
  public var notifications: Notifications
  public var downloads: Downloads

  public init(
    appearance: Appearance,
    browser: Browser,
    ghostty: Ghostty,
    terminal: Terminal,
    keymap: Keymap,
    session: Session,
    storage: Storage,
    notifications: Notifications,
    downloads: Downloads = Downloads()
  ) {
    self.downloads = downloads
    self.appearance = appearance
    self.browser = browser
    self.ghostty = ghostty
    self.terminal = terminal
    self.keymap = keymap
    self.session = session
    self.storage = storage
    self.notifications = notifications
  }

  public static let defaults = IbudoConfig(
    appearance: Appearance(
      themeSource: .default, theme: nil, backgroundOpacity: 0.5, backgroundGlass: .regular),
    browser: Browser(
      defaultSearchEngine: .default,
      pullRequestOpenDestination: .systemBrowser),
    ghostty: Ghostty(configPath: "~/.config/ghostty/config", readUserConfig: true),
    terminal: Terminal(
      global: Terminal.Global(shellIntegration: true),
      perPane: Terminal.PerPane(enabled: true),
      whenLastPaneExits: .default
    ),
    keymap: Keymap(
      leader: Shortcut("ctrl-,"), leaderTimeoutMilliseconds: 500,
      paletteNumberHintDelayMilliseconds: 200),
    session: Session(
      restoreOnStartup: .lastSession,
      restoreComposerDraft: .crashOnly),
    storage: Storage(
      composerSentLimit: 50, recentLocationsLimit: 100, githubCacheTTLMinutes: 10,
      runtimeLogRetentionDays: 7),
    notifications: Notifications(
      macosEnabled: true, soundEnabled: false, keepRecent: 200, dockBadgeEnabled: true)
  )

  public struct Appearance: Equatable, Sendable {
    public var themeSource: ThemeSource
    /// Names the picked theme when `themeSource` is not `.default`.
    public var theme: String?
    public var backgroundOpacity: Double
    public var backgroundGlass: BackgroundGlass
    public var bottomBar: BottomBar = .docked
    /// The sidebar the floating bar keeps showing while no sidebar is open; nil shows none.
    public var bottomBarPinnedSidebar: PanelModeID? = .git
    /// How visible the floating bar's side groups stay while the pointer is away from them.
    public var bottomBarFadedOpacity: Double = 0.2
    public var paneTabs: PaneTabs = .glass
    public var uiFont: String?
    /// A face name of `uiFont` (or of the system font), like "Light".
    public var uiFontStyle: String?
    public var uiFontSize: Double = FontResolver.baseUISize
    public var monoFont: String?
    public var monoFontSize: Double?
    /// 100...900.
    public var monoFontWeight: Int?
    /// A face name of `monoFont`, like "Italic".
    public var monoFontStyle: String?

    public var fontPreferences: FontPreferences {
      FontPreferences(
        uiFamily: uiFont, uiStyle: uiFontStyle, uiSize: uiFontSize,
        monoFamily: monoFont, monoSize: monoFontSize,
        monoWeight: monoFontWeight, monoStyle: monoFontStyle)
    }

    /// The picked theme as a source-qualified id (`ghostty:gruvbox`), or nil when nothing is picked.
    /// A value that already names a source (`installed:mine`) is used as written.
    public var pickedThemeID: String? {
      guard themeSource != .default, let theme, !theme.isEmpty else { return nil }
      if let colon = theme.firstIndex(of: ":"),
        ThemeSourceID(rawValue: String(theme[..<colon])) != nil
      {
        return theme
      }
      return (themeSource == .ghostty ? ThemeSourceID.ghostty : .bundled).qualify(theme)
    }
  }

  public enum ThemeSource: String, Sendable {
    /// Nothing is picked: the user's Ghostty colours, else a bundled theme following macOS.
    case `default`
    case ghostty
    case vscode
  }

  public enum BackgroundGlass: String, Sendable {
    case off
    case regular
    case clear
  }

  public enum BottomBar: String, Sendable {
    case docked
    case floating
  }

  public enum PaneTabs: String, Sendable {
    case classic
    case glass
  }

  /// Config value for "no sidebar" in `appearance.bottom_bar_pinned_sidebar`.
  public static let bottomBarPinnedSidebarNone = "none"
  /// Above this the faded groups read as a second, dimmed bar rather than faded chrome.
  public static let bottomBarFadedOpacityRange: ClosedRange<Double> = 0...0.4

  public struct Browser: Equatable, Sendable {
    public var defaultSearchEngine: BrowserSearchEngine
    public var pullRequestOpenDestination: GitHubPullRequestOpenDestination
  }

  public struct Ghostty: Equatable, Sendable {
    public var configPath: String
    public var readUserConfig: Bool
  }

  public struct Terminal: Equatable, Sendable {
    public var global: Global
    public var perPane: PerPane
    public var whenLastPaneExits: TerminalLastPaneExitPolicy
    public var newPanePosition: NewItemPosition = .default
    public var newTabPosition: NewItemPosition = .default
    /// Find unconfigured nvim from a pane's foreground job. Off also stops the plugin commands,
    /// which talk to Ibudo on the channel set when it attaches.
    public var nvimDiscovery = true
    /// Find unconfigured tmux from a pane's foreground job. Off also hides nvim running inside
    /// tmux, which Ibudo reaches through tmux.
    public var tmuxDiscovery = true

    public struct Global: Equatable, Sendable {
      public var shellIntegration: Bool
    }

    public struct PerPane: Equatable, Sendable {
      public var enabled: Bool
    }
  }

  public struct Keymap: Equatable, Sendable {
    public var leader: Shortcut
    public var leaderTimeoutMilliseconds: Int
    public var paletteNumberHintDelayMilliseconds: Int
  }

  public struct Session: Equatable, Sendable {
    public var restoreOnStartup: RestoreOnStartup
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

  /// An absent `directory` means every download asks where to save.
  public struct Downloads: Equatable, Sendable {
    public var directory: String?

    public init(directory: String? = nil) { self.directory = directory }

    /// The configured folder with a leading `~` expanded.
    public var resolvedDirectory: String? {
      guard let directory else { return nil }
      guard directory == "~" || directory.hasPrefix("~/") else { return directory }
      return NSString(string: directory).expandingTildeInPath
    }
  }

  public struct Notifications: Equatable, Sendable {
    public var macosEnabled: Bool
    public var soundEnabled: Bool
    public var keepRecent: Int
    public var dockBadgeEnabled: Bool
  }
}
