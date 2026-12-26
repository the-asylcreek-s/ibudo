import Foundation

public struct ThemeResolution: Equatable, Sendable {
  public enum Origin: Equatable, Sendable {
    /// The user named a theme.
    case picked
    /// Nothing picked; the user's Ghostty colours differ from Ghostty's built-in ones.
    case ghosttyConfig
    /// Nothing picked and no custom Ghostty colours: bundled Gruvbox Hard following macOS.
    case bundledDefault
  }

  public var theme: ThemeDefinition
  public var qualifiedID: String
  public var origin: Origin
  /// False for `.ghosttyConfig`: the terminal keeps the colours Ghostty already resolved.
  public var writesTerminalOverrides: Bool
  /// Why a picked theme was not used, or the bundled default could not be loaded.
  public var diagnostic: String?

  /// The picked theme's qualified id, or nil while the default chain is in use.
  public var pickedID: String? { origin == .picked ? qualifiedID : nil }

  public init(
    theme: ThemeDefinition, qualifiedID: String, origin: Origin, writesTerminalOverrides: Bool,
    diagnostic: String? = nil
  ) {
    self.theme = theme
    self.qualifiedID = qualifiedID
    self.origin = origin
    self.writesTerminalOverrides = writesTerminalOverrides
    self.diagnostic = diagnostic
  }
}
