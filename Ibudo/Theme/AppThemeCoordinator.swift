import Foundation
import IbudoAppShell
import IbudoCore
import IbudoStorage
import IbudoTerminalRuntime
import IbudoWebAssets
import Observation
import os

/// Resolves the configured theme and applies it: `ThemeState` (chrome and syntax) first, then the
/// terminals, which pick the colours up through the config bridge's `appearanceOverrides`.
/// Observable so views can follow `resolution`, which can change without the applied theme changing.
@MainActor @Observable
final class AppThemeCoordinator {
  static let shared = AppThemeCoordinator()

  /// Reloads every running terminal. Set once the terminal runtime exists; nothing to reload before that.
  var reloadTerminals: () -> Void = {}

  private(set) var resolution: ThemeResolution?
  let catalog: @MainActor (ConfigurationBootstrapResult) -> ThemeCatalog
  let ghosttyColors: @MainActor (ConfigurationBootstrapResult) -> ResolvedTerminalColors?
  let ghosttyDefaults: @MainActor () -> ResolvedTerminalColors?
  let systemAppearance: @MainActor () -> ThemeDefinition.Appearance
  private(set) var configuration: ConfigurationBootstrapResult?
  private var generation = 0
  private var observer: SystemAppearanceObserver?

  init(
    catalog: @escaping @MainActor (ConfigurationBootstrapResult) -> ThemeCatalog =
      AppThemeCoordinator.productionCatalog,
    ghosttyColors: @escaping @MainActor (ConfigurationBootstrapResult) -> ResolvedTerminalColors? = {
      TerminalConfigRuntimeBridge().ghosttyColors(configuration: $0)
    },
    ghosttyDefaults: @escaping @MainActor () -> ResolvedTerminalColors? = {
      GhosttyTerminalRuntimeAdapter.defaultColors
    },
    systemAppearance: @escaping @MainActor () -> ThemeDefinition.Appearance = {
      SystemAppearanceObserver.readSystemAppearance()
    }
  ) {
    self.catalog = catalog
    self.ghosttyColors = ghosttyColors
    self.ghosttyDefaults = ghosttyDefaults
    self.systemAppearance = systemAppearance
  }

  /// Resolves the theme `configuration` asks for and applies it. Returns why the pick was not used,
  /// if it was not. A newer call supersedes this one while it is resolving.
  @discardableResult
  func resolveAndApply(_ configuration: ConfigurationBootstrapResult) async -> String? {
    self.configuration = configuration
    generation += 1
    let mine = generation
    let catalog = catalog(configuration)
    let ghosttyColors = ghosttyColors
    let ghosttyDefaults = ghosttyDefaults
    let resolved = await DefaultThemeResolver.resolve(
      picked: configuration.config.appearance.pickedThemeID, catalog: catalog,
      ghostty: { await ghosttyColors(configuration) },
      ghosttyDefaults: { await ghosttyDefaults() },
      system: systemAppearance())
    if mine == generation { apply(resolved) }
    return resolved.diagnostic
  }

  /// Applies a theme and reloads the terminals when what they would render changed.
  func apply(_ resolution: ThemeResolution) {
    let state = ThemeState.shared
    let changed =
      state.theme != resolution.theme
      || state.writesTerminalOverrides != resolution.writesTerminalOverrides
    self.resolution = resolution
    state.apply(resolution.theme, writesTerminalOverrides: resolution.writesTerminalOverrides)
    if changed { reloadTerminals() }
  }

  /// Applies a theme by its source-qualified id, as the config's `theme` would name it. Returns
  /// whether it was applied.
  @discardableResult
  func pick(_ qualifiedID: String) async -> Bool {
    guard let configuration,
      let theme = try? await catalog(configuration).load(qualified: qualifiedID)
    else { return false }
    generation += 1
    apply(
      ThemeResolution(
        theme: theme, qualifiedID: qualifiedID, origin: .picked, writesTerminalOverrides: true))
    return true
  }

  /// Re-resolves when macOS switches between light and dark, while the bundled default is in use.
  /// A picked theme or the user's Ghostty colours do not follow the system.
  func followSystemAppearance(
    systemCenter: NotificationCenter = DistributedNotificationCenter.default(),
    appCenter: NotificationCenter = .default,
    read: (@MainActor () -> ThemeDefinition.Appearance)? = nil
  ) {
    observer?.stop()
    observer = SystemAppearanceObserver(
      systemCenter: systemCenter, appCenter: appCenter, read: read ?? systemAppearance
    ) { [weak self] _ in
      guard let self, resolution?.origin == .bundledDefault, let configuration else { return }
      Task { await self.resolveAndApply(configuration) }
    }
  }

  /// `<config root>/themes`, where installed themes live.
  static func installedThemesDirectory(_ configuration: ConfigurationBootstrapResult) -> URL {
    configuration.paths.configURL.deletingLastPathComponent()
      .appendingPathComponent("themes", isDirectory: true)
  }

  /// Themes the user installed, then Ghostty theme files (the user's own, then Ghostty's built-in
  /// ones, as Ghostty resolves them), then the ones shipped in the app.
  static func productionCatalog(_ configuration: ConfigurationBootstrapResult) -> ThemeCatalog {
    productionCatalog(
      configuration,
      ghosttyBuiltInThemes: GhosttyTerminalRuntimeAdapter.builtInThemesDirectory)
  }

  static func productionCatalog(
    _ configuration: ConfigurationBootstrapResult, ghosttyBuiltInThemes: URL?
  ) -> ThemeCatalog {
    let ghosttyConfig = NSString(string: configuration.config.ghostty.configPath)
      .expandingTildeInPath
    let ghosttyThemes = URL(fileURLWithPath: ghosttyConfig).deletingLastPathComponent()
      .appendingPathComponent("themes", isDirectory: true)
    let ghosttyBuiltIn = ghosttyBuiltInThemes.map { directory in
      cachedBuiltIn(at: directory) { GhosttyFilesThemeSource(directories: [$0]) }
    }
    var sources: [any ThemeSource] = [
      InstalledThemeSource(directory: installedThemesDirectory(configuration)),
      GhosttyFilesThemeSource(directories: [ghosttyThemes], fallback: ghosttyBuiltIn),
    ]
    if let bundled = IbudoWebAssets.bundledThemesDirectory {
      sources.append(cachedBuiltIn(at: bundled) { BundledThemeSource(directory: $0) })
    }
    return ThemeCatalog(sources: sources)
  }

  /// The built-in themes never change while the app runs, so each directory is parsed once per process.
  private static let builtInThemes = OSAllocatedUnfairLock(
    initialState: [String: CachedThemeSource]())

  private static func cachedBuiltIn(
    at directory: URL, make: @Sendable (URL) -> any ThemeSource
  ) -> CachedThemeSource {
    builtInThemes.withLock { cache in
      if let cached = cache[directory.path] { return cached }
      let cached = CachedThemeSource(make(directory))
      cache[directory.path] = cached
      return cached
    }
  }
}
