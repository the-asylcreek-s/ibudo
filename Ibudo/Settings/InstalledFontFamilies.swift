import CoreText
import Foundation
import Observation

/// The font families the Settings pickers offer. Enumerated off the main actor each time Typography
/// opens, so a font installed while Ibudo runs shows up without a watcher.
@MainActor @Observable
final class InstalledFontFamilies {
  private(set) var all: [String] = []
  private(set) var fixedPitch: [String] = []

  func refresh() async {
    let families = await Task.detached { Self.enumerate() }.value
    all = families.all
    fixedPitch = families.fixedPitch
  }

  private nonisolated static func enumerate() -> (all: [String], fixedPitch: [String]) {
    let all = (CTFontManagerCopyAvailableFontFamilyNames() as? [String]) ?? []
    let descriptors =
      CTFontCollectionCreateMatchingFontDescriptors(CTFontCollectionCreateFromAvailableFonts(nil))
      as? [CTFontDescriptor] ?? []
    var fixedPitch: Set<String> = []
    for descriptor in descriptors {
      guard
        let traits = CTFontDescriptorCopyAttribute(descriptor, kCTFontTraitsAttribute)
          as? [CFString: Any],
        let symbolic = traits[kCTFontSymbolicTrait] as? NSNumber,
        CTFontSymbolicTraits(rawValue: symbolic.uint32Value).contains(.traitMonoSpace),
        let family = CTFontDescriptorCopyAttribute(descriptor, kCTFontFamilyNameAttribute)
          as? String
      else { continue }
      fixedPitch.insert(family)
    }
    return (all.sorted(by: inCaseInsensitiveOrder), fixedPitch.sorted(by: inCaseInsensitiveOrder))
  }

  private nonisolated static func inCaseInsensitiveOrder(_ a: String, _ b: String) -> Bool {
    a.localizedCaseInsensitiveCompare(b) == .orderedAscending
  }
}
