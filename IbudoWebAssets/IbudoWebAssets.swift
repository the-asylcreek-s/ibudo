import Foundation

public enum IbudoWebAssets {
  public static var bundle: Bundle {
    #if SWIFT_PACKAGE
      Bundle.module
    #else
      Bundle(for: IbudoWebAssetsBundleToken.self)
    #endif
  }

  /// VS Code colour themes shipped in the app (`NativeSyntax/themes`).
  public static var bundledThemesDirectory: URL? {
    bundle.url(forResource: "NativeSyntax", withExtension: nil)?
      .appendingPathComponent("themes", isDirectory: true)
  }
}

private final class IbudoWebAssetsBundleToken: NSObject {}
