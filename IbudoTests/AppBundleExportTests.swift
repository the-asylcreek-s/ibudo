import CoreText
import IbudoAppShell
import XCTest

final class AppBundleExportTests: XCTestCase {
  func testAppBundleExportsBonsplitTabDragTypes() throws {
    let declarations = try XCTUnwrap(
      Bundle.main.object(forInfoDictionaryKey: "UTExportedTypeDeclarations")
        as? [[String: Any]]
    )
    let identifiers = Set(declarations.compactMap { $0["UTTypeIdentifier"] as? String })

    XCTAssertTrue(identifiers.contains("com.splittabbar.tabitem"))
    XCTAssertTrue(identifiers.contains("com.splittabbar.tabtransfer"))
  }

  func testAppBundlePackagesMapleMonoFonts() throws {
    let fontsPath = try XCTUnwrap(
      Bundle.main.object(forInfoDictionaryKey: "ATSApplicationFontsPath") as? String
    )
    XCTAssertEqual(fontsPath, "fonts")

    let fontsDirectory = try XCTUnwrap(Bundle.main.resourceURL)
      .appendingPathComponent(fontsPath, isDirectory: true)
    let expectedFiles = [
      "MapleMono[wght].ttf",
      "MapleMono-Italic[wght].ttf",
      "LICENSE.txt",
    ]
    for filename in expectedFiles {
      let fileURL = fontsDirectory.appendingPathComponent(filename)
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: fileURL.path),
        "Missing bundled font resource: \(filename)"
      )
    }

    for fontFilename in ["MapleMono[wght].ttf", "MapleMono-Italic[wght].ttf"] {
      let fontURL = fontsDirectory.appendingPathComponent(fontFilename)
      let descriptors = try XCTUnwrap(
        CTFontManagerCreateFontDescriptorsFromURL(fontURL as CFURL) as? [CTFontDescriptor]
      )
      XCTAssertFalse(descriptors.isEmpty, "No font descriptors found in \(fontFilename)")
      let families = Set(
        descriptors.compactMap {
          CTFontDescriptorCopyAttribute($0, kCTFontFamilyNameAttribute) as? String
        }
      )
      XCTAssertTrue(
        families.contains(IbudoTheme.uiFontName),
        "Expected \(IbudoTheme.uiFontName) in \(fontFilename), found \(families)"
      )
    }
  }
}
