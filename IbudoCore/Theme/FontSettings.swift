import Foundation

public enum FontFamily: Equatable, Sendable {
  case system
  case named(String)
}

/// What the user set in `appearance.*`; nil means "not set".
public struct FontPreferences: Equatable, Sendable {
  public var uiFamily: String?
  public var uiSize: Double
  public var monoFamily: String?
  public var monoSize: Double?
  /// 100...900.
  public var monoWeight: Int?

  public init(
    uiFamily: String? = nil,
    uiSize: Double = FontResolver.baseUISize,
    monoFamily: String? = nil,
    monoSize: Double? = nil,
    monoWeight: Int? = nil
  ) {
    self.uiFamily = uiFamily
    self.uiSize = uiSize
    self.monoFamily = monoFamily
    self.monoSize = monoSize
    self.monoWeight = monoWeight
  }
}

/// The font Ghostty would use from the user's own config, before Ibudo injects anything.
public struct GhosttyFontDefaults: Equatable, Sendable {
  /// Empty means unset; the first entry is the primary family.
  public var families: [String]
  public var size: Double

  public init(families: [String] = [], size: Double = FontResolver.baseUISize) {
    self.families = families
    self.size = size
  }
}

/// What to inject into the terminal config. Size and weight are only set when the user set them,
/// so a user's own Ghostty values are never overridden.
public struct TerminalFontPlan: Equatable, Sendable {
  public var family: String?
  public var size: Double?
  public var weight: Int?

  public init(family: String? = nil, size: Double? = nil, weight: Int? = nil) {
    self.family = family
    self.size = size
    self.weight = weight
  }
}

public struct ResolvedFonts: Equatable, Sendable {
  public var ui: FontFamily
  public var uiSize: Double
  public var mono: FontFamily
  public var monoSize: Double
  public var monoWeight: Int
  public var terminal: TerminalFontPlan

  public init(
    ui: FontFamily, uiSize: Double, mono: FontFamily, monoSize: Double, monoWeight: Int,
    terminal: TerminalFontPlan
  ) {
    self.ui = ui
    self.uiSize = uiSize
    self.mono = mono
    self.monoSize = monoSize
    self.monoWeight = monoWeight
    self.terminal = terminal
  }

  public var uiScale: Double { uiSize / FontResolver.baseUISize }

  public func scaledUI(_ literal: Double) -> Double { literal * uiScale }
}

public enum FontResolver {
  public static let baseUISize = 13.0
  public static let defaultMonoWeight = 400
  /// Whole points offered in Settings and accepted in the config file.
  public static let uiSizeRange: ClosedRange<Double> = 12...20
  public static let monoSizeRange: ClosedRange<Double> = 10...18
  public static let weightRange: ClosedRange<Int> = 100...900
  public static let systemMonospacedFamily = ".AppleSystemUIFontMonospaced"

  /// `ghostty` is nil when Ghostty's own font could not be read.
  public static func resolve(_ preferences: FontPreferences, ghostty: GhosttyFontDefaults?)
    -> ResolvedFonts
  {
    let uiFamily = nonEmpty(preferences.uiFamily)
    let monoFamily = nonEmpty(preferences.monoFamily)
    let ghosttyFamily = ghostty?.families.first { !$0.isEmpty }

    let mono: FontFamily
    if let name = monoFamily ?? ghosttyFamily, name != systemMonospacedFamily {
      mono = .named(name)
    } else {
      mono = .system
    }

    // Ghostty's own family needs no override, which keeps its bold and italic settings.
    let terminalFamily: String?
    if let monoFamily, monoFamily != ghosttyFamily {
      terminalFamily = monoFamily
    } else if monoFamily != nil {
      terminalFamily = nil
    } else if ghostty != nil, ghosttyFamily == nil {
      terminalFamily = systemMonospacedFamily
    } else {
      terminalFamily = nil
    }

    return ResolvedFonts(
      ui: uiFamily.map(FontFamily.named) ?? .system,
      uiSize: preferences.uiSize,
      mono: mono,
      monoSize: preferences.monoSize ?? ghostty?.size ?? baseUISize,
      monoWeight: preferences.monoWeight ?? defaultMonoWeight,
      terminal: TerminalFontPlan(
        family: terminalFamily, size: preferences.monoSize, weight: preferences.monoWeight)
    )
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    return value
  }
}

/// Choices and labels for the Typography pop-ups in Settings.
public enum FontMenu {
  public static let uiSizes = Array(Int(FontResolver.uiSizeRange.lowerBound)...Int(FontResolver.uiSizeRange.upperBound))
  public static let monoSizes = Array(Int(FontResolver.monoSizeRange.lowerBound)...Int(FontResolver.monoSizeRange.upperBound))
  public static let weights: [(value: Int, name: String)] = [
    (100, "Thin"), (200, "Extra Light"), (300, "Light"), (400, "Regular"), (500, "Medium"),
    (600, "Semibold"), (700, "Bold"), (800, "Extra Bold"), (900, "Black"),
  ]

  /// "13" for whole points, "13.5" otherwise.
  public static func sizeText(_ size: Double) -> String {
    size == size.rounded() ? String(Int(size)) : String(size)
  }

  public static func weightName(_ weight: Int) -> String {
    weights.first { $0.value == weight }?.name ?? String(weight)
  }

  /// What the unset item of the monospace font pop-up resolves to.
  public static func defaultMonoFontLabel(_ defaults: ResolvedFonts) -> String {
    switch defaults.mono {
    case .system: "System monospace"
    case .named(let name): "From Ghostty (\(name))"
    }
  }

  /// An explicit way to pin the system font when Ghostty supplies a family; nil when the unset item
  /// already means the system font.
  public static func systemMonoChoice(_ defaults: ResolvedFonts) -> (value: String, label: String)? {
    guard case .named = defaults.mono else { return nil }
    return (FontResolver.systemMonospacedFamily, "System monospace")
  }

  public static func defaultSizeLabel(_ size: Double) -> String { "Default (\(sizeText(size)))" }
}
