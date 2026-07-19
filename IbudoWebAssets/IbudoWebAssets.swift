import Foundation

public enum IbudoWebAssets {
  public static var bundle: Bundle {
    #if SWIFT_PACKAGE
      Bundle.module
    #else
      Bundle(for: IbudoWebAssetsBundleToken.self)
    #endif
  }
}

private final class IbudoWebAssetsBundleToken: NSObject {}
