import IbudoCore
import Observation

/// The effective fonts. Tokens in `IbudoTheme+Fonts` read this, so SwiftUI views refresh through
/// observation and native views through `AppAppearanceState.refreshNativeAppearance()`.
@MainActor @Observable
public final class FontState {
  public static let shared = FontState()

  public private(set) var fonts = FontResolver.resolve(FontPreferences(), ghostty: nil)

  private init() {}

  public func apply(_ fonts: ResolvedFonts) {
    guard self.fonts != fonts else { return }
    self.fonts = fonts
    AppAppearanceState.refreshNativeAppearance()
  }
}
