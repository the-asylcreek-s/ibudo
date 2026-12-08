import Foundation
import IbudoAppShell
import IbudoCore
import IbudoStorage
import IbudoTerminalRuntime
import IbudoWebAssets

/// Resolves the configured theme and applies it: `ThemeState` (chrome and syntax) first, then the
/// terminals, which pick the colours up through the config bridge's `appearanceOverrides`.
@MainActor
final class AppThemeCoordinator {
  static let shared = AppThemeCoordinator()

  /// Reloads every running terminal. Set once the terminal runtime exists; nothing to reload before that.
  var reloadTerminals: () -> Void = {}

  private(set) var resolution: ThemeResolution?
  private let catalog: @MainActor (ConfigurationBootstrapResult) -> ThemeCatalog
  private var configuration: ConfigurationBootstrapResult?
  private var generation = 0

  init(
    catalog: @escaping @MainActor (ConfigurationBootstrapResult) -> ThemeCatalog =
      AppThemeCoordinator.productionCatalog
  ) {
    self.catalog = catalog
  }

  /// Resolves the theme `configuration` picks and applies it. Returns why the pick was not used, if
  /// it was not. A newer call supersedes this one while it is resolving.
  @discardableResult
  func resolveAndApply(_ configuration: ConfigurationBootstrapResult) async -> String? {
    self.configuration = configuration
    generation += 1
    let mine = generation
    var resolved = ThemeResolution(
      theme: .gruvboxDark, qualifiedID: "gruvbox-dark", origin: .bundledDefault,
      writesTerminalOverrides: false)
    if let picked = configuration.config.appearance.pickedThemeID {
      do {
        resolved = ThemeResolution(
          theme: try await catalog(configuration).load(qualified: picked), qualifiedID: picked,
          origin: .picked, writesTerminalOverrides: true)
      } catch {
        resolved.diagnostic =
          "Theme '\(picked)' could not be loaded (\((error as? ThemeError) == .notFound ? "not found" : "unreadable or invalid")); using the default."
      }
    }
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

  /// Applies a theme by its source-qualified id, as the config's `theme` would name it.
  func pick(_ qualifiedID: String) async {
    guard let configuration,
      let theme = try? await catalog(configuration).load(qualified: qualifiedID)
    else { return }
    generation += 1
    apply(
      ThemeResolution(
        theme: theme, qualifiedID: qualifiedID, origin: .picked, writesTerminalOverrides: true))
  }

  /// Themes the user installed, then Ghostty theme files, then the ones shipped in the app.
  static func productionCatalog(_ configuration: ConfigurationBootstrapResult) -> ThemeCatalog {
    let configRoot = configuration.paths.configURL.deletingLastPathComponent()
    let ghosttyConfig = NSString(string: configuration.config.ghostty.configPath)
      .expandingTildeInPath
    let ghosttyThemes = URL(fileURLWithPath: ghosttyConfig).deletingLastPathComponent()
      .appendingPathComponent("themes", isDirectory: true)
    var sources: [any ThemeSource] = [
      InstalledThemeSource(directory: configRoot.appendingPathComponent("themes", isDirectory: true)),
      GhosttyFilesThemeSource(directories: [ghosttyThemes]),
    ]
    if let bundled = IbudoWebAssets.bundledThemesDirectory {
      sources.append(BundledThemeSource(directory: bundled))
    }
    return ThemeCatalog(sources: sources)
  }
}
