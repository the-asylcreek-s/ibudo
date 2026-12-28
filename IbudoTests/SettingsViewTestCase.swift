import AppKit
import IbudoAppShell
import IbudoCore
import IbudoStorage
import SwiftUI
import XCTest

/// A configuration owner over a temporary config folder, and hosted settings pages to read it in.
@MainActor
class SettingsViewTestCase: XCTestCase {
  private(set) var root: URL!
  private(set) var owner: AppConfigurationOwner!
  private var originalFonts: ResolvedFonts!

  override func setUpWithError() throws {
    // The owner applies its fonts to the shared `FontState`; restore them for later tests.
    originalFonts = FontState.shared.fonts
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let configuration = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
      .bootstrap()
    owner = AppConfigurationOwner(configuration: configuration)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: root)
    AppAppearanceState.shared.apply(opacity: 0.5, glass: "regular")
    owner = nil
    FontState.shared.apply(originalFonts)
  }

  func assertAsync(
    _ expected: Bool, _ expression: @autoclosure () async throws -> Bool,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let actual = try await expression()
    XCTAssertEqual(actual, expected, file: file, line: line)
  }

  /// SwiftUI only publishes its accessibility tree while an assistive client is present.
  func enableAccessibility() -> () -> Void {
    let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    let previous = NSApplication.shared.accessibilityAttributeValue(attribute)
    NSApp.accessibilitySetValue(true, forAttribute: attribute)
    return { NSApp.accessibilitySetValue(previous ?? false, forAttribute: attribute) }
  }

  /// The window is tall enough that the form creates every row.
  func settingsPage(
    _ category: ConfigurationSettingCategory, routing: CommandRoutingRuntime? = nil,
    navigation: SettingsNavigationModel = SettingsNavigationModel(), height: CGFloat = 4000
  ) async throws -> (window: NSWindow, elements: () -> [String: Any]) {
    navigation.select(category.rawValue)
    let view = NSHostingView(
      rootView: SettingsRootView(
        configuration: owner, navigation: navigation, remoteServers: nil, routing: routing))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 700, height: height), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    window.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(5))
    window.layoutIfNeeded()

    let elements: () -> [String: Any] = {
      var found: [String: Any] = [:]
      for element in self.accessibilityTree(view) {
        if let identifier = element.accessibilityIdentifier?(), !identifier.isEmpty,
          !(found[identifier] is NSPopUpButton)
        {
          found[identifier] = element
        }
      }
      return found
    }
    return (window, elements)
  }

  func accessibilityTree(_ root: Any) -> [AnyObject] {
    var found: [AnyObject] = []
    // A view is often both a subview and an accessibility child, and so is everything below it.
    var seen: Set<ObjectIdentifier> = []
    func collect(_ element: Any, depth: Int) {
      let object = element as AnyObject
      guard depth < 25, seen.insert(ObjectIdentifier(object)).inserted else { return }
      found.append(object)
      let subviews = (element as? NSView)?.subviews ?? []
      for child in (object.accessibilityChildren?() ?? []) + subviews {
        collect(child, depth: depth + 1)
      }
    }
    collect(root, depth: 0)
    return found
  }

  /// A static text's string. `accessibilityValue()` is ambiguous on `AnyObject`.
  func accessibilityText(_ element: NSObject) -> String? {
    let selector = NSSelectorFromString("accessibilityValue")
    guard element.responds(to: selector) else { return nil }
    return element.perform(selector)?.takeUnretainedValue() as? String
  }
}
