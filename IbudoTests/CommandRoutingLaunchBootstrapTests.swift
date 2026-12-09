import AppKit
import XCTest

@MainActor
final class CommandRoutingLaunchBootstrapTests: XCTestCase {
  override func setUp() {
    super.setUp()
    // Dispatch reads `NSApp.keyWindow` for events without a window; `NSApp` is nil until the
    // application exists, and a parallel worker may run this class first.
    _ = NSApplication.shared
  }
}
