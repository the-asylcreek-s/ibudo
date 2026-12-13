import AppKit
import IbudoCore
import SwiftUI

/// Font tokens read `FontState`. UI sizes are literals at the default 13 pt and scale with
/// `appearance.ui_font_size`; code sizes are `appearance.mono_font_size` plus an offset.
extension IbudoTheme {
  @MainActor private static var fonts: ResolvedFonts { FontState.shared.fonts }

  /// A layout metric written for the default 13 pt interface size, scaled with
  /// `appearance.ui_font_size`, rounded to half points. It is the metric itself at 13.
  @MainActor public static func scaled(_ metric: CGFloat) -> CGFloat {
    guard fonts.uiScale != 1 else { return metric }
    return (CGFloat(fonts.scaledUI(Double(metric))) * 2).rounded() / 2
  }

  /// What `scaled` adds to the metric: padding on top of a system-sized control, 0 at 13.
  @MainActor public static func scaledExtra(_ metric: CGFloat) -> CGFloat { scaled(metric) - metric }

  @MainActor public static func uiFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
    let size = fonts.scaledUI(size)
    let plain: NSFont
    switch fonts.ui {
    case .system: plain = NSFont.systemFont(ofSize: size, weight: weight)
    case .named(let name):
      plain = namedFont(name, size: size, weight: weight)
        ?? NSFont.systemFont(ofSize: size, weight: weight)
    }
    return styled(plain, family: uiFamilyName, style: fonts.uiStyle, weight: weight)
  }

  @MainActor public static func swiftUIFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
    // A chosen face is an exact font, so weight is baked in rather than applied on top.
    if fonts.uiStyle != nil { return Font(uiFont(size: size, weight: nsWeight(weight))) }
    let size = fonts.scaledUI(size)
    if case .named(let name) = fonts.ui, NSFont(name: name, size: size) != nil {
      return .custom(name, size: size).weight(weight)
    }
    return .system(size: size, weight: weight)
  }

  /// SF Symbols keep the system family and only follow the UI size.
  @MainActor public static func iconFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
    .system(size: fonts.scaledUI(size), weight: weight)
  }

  /// `weight` defaults to `appearance.mono_font_weight`.
  @MainActor public static func codeFont(offset: CGFloat = 0, weight: NSFont.Weight? = nil)
    -> NSFont
  {
    let size = fonts.monoSize + offset
    let weight = weight ?? nsWeight(fonts.monoWeight)
    var plain = NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    if case .named(let name) = fonts.mono, let font = namedFont(name, size: size, weight: weight) {
      plain = font
    }
    return styled(plain, family: monoFamilyName, style: fonts.monoStyle, weight: weight)
  }

  @MainActor public static func swiftUICodeFont(offset: CGFloat = 0, weight: Font.Weight? = nil)
    -> Font
  {
    if fonts.monoStyle != nil { return Font(codeFont(offset: offset, weight: weight.map(nsWeight))) }
    let size = fonts.monoSize + offset
    let weight = weight ?? swiftUIWeight(fonts.monoWeight)
    if case .named(let name) = fonts.mono, NSFont(name: name, size: size) != nil {
      return .custom(name, size: size).weight(weight)
    }
    return .system(size: size, weight: weight, design: .monospaced)
  }

  private struct FontCacheKey: Hashable {
    let name: String
    let size: CGFloat
    let weight: CGFloat
  }

  /// Font lookups are repeated on every view update; keys are small because sizes and weights are
  /// few. Only found fonts are cached, so a font installed while the app runs is picked up.
  @MainActor private static var fontCache: [FontCacheKey: NSFont] = [:]

  @MainActor private static func cached(
    _ name: String, size: CGFloat, weight: CGFloat, make: () -> NSFont?
  ) -> NSFont? {
    let key = FontCacheKey(name: name, size: size, weight: weight)
    if let font = fontCache[key] { return font }
    guard let font = make() else { return nil }
    if fontCache.count > 256 { fontCache.removeAll() }
    fontCache[key] = font
    return font
  }

  @MainActor private static func namedFont(_ family: String, size: CGFloat, weight: NSFont.Weight)
    -> NSFont?
  {
    cached(family, size: size, weight: weight.rawValue) {
      NSFont(
        descriptor: NSFontDescriptor(fontAttributes: [
          .family: family, .traits: [NSFontDescriptor.TraitKey.weight: weight],
        ]), size: size)
    }
  }

  @MainActor private static var uiFamilyName: String {
    if case .named(let name) = fonts.ui { return name }
    return ".AppleSystemUIFont"
  }

  @MainActor private static var monoFamilyName: String {
    if case .named(let name) = fonts.mono { return name }
    return FontResolver.systemMonospacedFamily
  }

  /// A chosen face replaces regular text outright. Heavier text keeps the weight its call site asked
  /// for and only follows the face's italic. A face that is not installed leaves `plain` alone.
  @MainActor private static func styled(
    _ plain: NSFont, family: String, style: String?, weight: NSFont.Weight
  ) -> NSFont {
    guard let face = face(family: family, style: style, size: plain.pointSize) else { return plain }
    if weight == .regular { return face }
    return face.fontDescriptor.symbolicTraits.contains(.italic)
      ? NSFontManager.shared.convert(plain, toHaveTrait: .italicFontMask) : plain
  }

  /// Built by PostScript name: looking the weight up by family only lands on the nearest face.
  /// Only found faces are cached, so a font installed while the app runs is picked up.
  @MainActor private static func face(family: String, style: String?, size: CGFloat) -> NSFont? {
    guard let style else { return nil }
    let key = "\(family)\n\(style)"
    if let name = faceNames[key] {
      return cached("face:\(name)", size: size, weight: 0) { NSFont(name: name, size: size) }
    }
    guard
      let name = NSFontManager.shared.availableMembers(ofFontFamily: family)?
        .first(where: { $0.count > 1 && $0[1] as? String == style })?.first as? String
    else { return nil }
    faceNames[key] = name
    return cached("face:\(name)", size: size, weight: 0) { NSFont(name: name, size: size) }
  }

  @MainActor private static var faceNames: [String: String] = [:]

  /// Nearest named weight for a CSS-style 100...900 value.
  private static func weightIndex(_ wght: Int) -> Int { min(max((wght + 50) / 100 - 1, 0), 8) }

  private static func nsWeight(_ wght: Int) -> NSFont.Weight {
    [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black][
      weightIndex(wght)]
  }

  private static func nsWeight(_ weight: Font.Weight) -> NSFont.Weight {
    switch weight {
    case .ultraLight: .ultraLight
    case .thin: .thin
    case .light: .light
    case .medium: .medium
    case .semibold: .semibold
    case .bold: .bold
    case .heavy: .heavy
    case .black: .black
    default: .regular
    }
  }

  private static func swiftUIWeight(_ wght: Int) -> Font.Weight {
    [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black][
      weightIndex(wght)]
  }
}
