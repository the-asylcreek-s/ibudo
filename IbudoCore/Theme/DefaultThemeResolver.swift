import Foundation

/// The colours Ghostty resolved for a config, from `TerminalResolvedAppearance`.
public struct ResolvedTerminalColors: Equatable, Sendable {
  public var background: ThemeColor
  public var foreground: ThemeColor
  /// nil when the cursor follows the cell (`cell-foreground`) or is unset.
  public var cursor: ThemeColor?
  /// ANSI colours 0...15.
  public var palette: [Int: ThemeColor]

  public init(
    background: ThemeColor, foreground: ThemeColor, cursor: ThemeColor? = nil,
    palette: [Int: ThemeColor] = [:]
  ) {
    self.background = background
    self.foreground = foreground
    self.cursor = cursor
    self.palette = palette
  }

  /// nil when background or foreground is missing.
  public init?(colors: [String: String], palette: [String: String]) {
    guard let background = colors["background"].flatMap(ThemeColor.init(hex:)),
      let foreground = colors["foreground"].flatMap(ThemeColor.init(hex:))
    else { return nil }
    self.init(
      background: background, foreground: foreground,
      cursor: colors["cursor-color"].flatMap(ThemeColor.init(hex:)),
      palette: Dictionary(
        uniqueKeysWithValues: palette.compactMap { key, value in
          guard let index = Int(key), (0...15).contains(index), let color = ThemeColor(hex: value)
          else { return nil }
          return (index, color)
        }))
  }
}

public enum DefaultThemeResolver {
  public static func bundledDefaultID(for appearance: ThemeDefinition.Appearance) -> String {
    ThemeSourceID.bundled.qualify(
      appearance == .dark ? "gruvbox-dark-hard" : "gruvbox-light-hard")
  }

  /// A valid pick wins. Otherwise the user's own Ghostty colours, when they differ from Ghostty's
  /// built-ins. Otherwise bundled Gruvbox Hard in the system's appearance.
  /// `ghostty` and `ghosttyDefaults` are only called when the chain reaches them.
  public static func resolve(
    picked: String?, catalog: ThemeCatalog,
    ghostty: @Sendable () async -> ResolvedTerminalColors?,
    ghosttyDefaults: @Sendable () async -> ResolvedTerminalColors?,
    system: ThemeDefinition.Appearance
  ) async -> ThemeResolution {
    let preloaded = await preload(picked: picked, catalog: catalog, system: system)
    if let picked = preloaded.picked { return picked }
    let configured = await ghostty()
    let defaults = configured == nil ? nil : await ghosttyDefaults()
    return finalize(preloaded, ghostty: { configured }, ghosttyDefaults: { defaults })
  }

  /// Theme files pre-loaded off the main actor so warm launch can finish theme resolution
  /// synchronously without suspending before the first window frame.
  public struct PreloadedTheme: Sendable {
    fileprivate let picked: ThemeResolution?
    fileprivate let pickedDiagnostic: String?
    fileprivate let bundledDefault: ThemeResolution
  }

  /// Loads theme files off the main actor. Ghostty color inspection still runs synchronously on
  /// the main actor via `finalize(_:ghostty:ghosttyDefaults:)` only when no picked theme loaded.
  public static func preload(
    picked: String?, catalog: ThemeCatalog, system: ThemeDefinition.Appearance
  ) async -> PreloadedTheme {
    var diagnostic: String?
    if let picked {
      do {
        let theme = try await catalog.load(qualified: picked)
        let resolution = ThemeResolution(
          theme: theme, qualifiedID: picked, origin: .picked, writesTerminalOverrides: true,
          diagnostic: nil)
        return PreloadedTheme(
          picked: resolution, pickedDiagnostic: nil, bundledDefault: resolution)
      } catch {
        diagnostic = "Theme '\(picked)' could not be loaded (\(describe(error))); using the default."
      }
    }

    let id = bundledDefaultID(for: system)
    let bundled: ThemeResolution
    do {
      bundled = ThemeResolution(
        theme: try await catalog.load(qualified: id), qualifiedID: id, origin: .bundledDefault,
        writesTerminalOverrides: true, diagnostic: diagnostic)
    } catch {
      bundled = ThemeResolution(
        theme: .gruvboxDark, qualifiedID: id, origin: .bundledDefault,
        writesTerminalOverrides: true,
        diagnostic: diagnostic ?? "Bundled theme '\(id)' could not be loaded (\(describe(error)))")
    }
    return PreloadedTheme(picked: nil, pickedDiagnostic: diagnostic, bundledDefault: bundled)
  }

  public static func finalize(
    _ preloaded: PreloadedTheme,
    ghostty: () -> ResolvedTerminalColors?,
    ghosttyDefaults: () -> ResolvedTerminalColors?
  ) -> ThemeResolution {
    if let picked = preloaded.picked { return picked }
    if let configured = ghostty(), let defaults = ghosttyDefaults(), configured != defaults {
      return ThemeResolution(
        theme: ghosttyConfigTheme(configured),
        qualifiedID: ThemeSourceID.ghosttyConfig.qualify("config"),
        origin: .ghosttyConfig,
        writesTerminalOverrides: false,
        diagnostic: preloaded.pickedDiagnostic)
    }
    return preloaded.bundledDefault
  }

  /// What the theme list says under "Default": where the colours come from right now.
  public static func summary(for resolution: ThemeResolution) -> String {
    switch resolution.origin {
    case .ghosttyConfig: "Your Ghostty colours"
    case .bundledDefault: "\(resolution.theme.name) (follows macOS)"
    case .picked: resolution.theme.name
    }
  }

  /// Carries the Ghostty palette so the chrome and syntax colours still follow the terminal.
  static func ghosttyConfigTheme(_ colors: ResolvedTerminalColors) -> ThemeDefinition {
    var file = GhosttyThemeFile()
    file.background = colors.background
    file.foreground = colors.foreground
    file.cursorColor = colors.cursor
    file.palette = colors.palette
    // Background and foreground are present, so the mapper cannot fail.
    return
      (try? GhosttyThemeMapper.definition(
        id: ThemeSourceID.ghosttyConfig.qualify("config"), name: "Ghostty config", from: file))
      ?? .gruvboxDark
  }

  private static func describe(_ error: Error) -> String {
    (error as? ThemeError) == .notFound ? "not found" : "unreadable or invalid"
  }
}
