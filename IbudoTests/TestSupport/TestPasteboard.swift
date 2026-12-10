import AppKit
import XCTest

extension XCTestCase {
  /// A pasteboard no other test or process shares, released when the test ends.
  @MainActor
  func makeTestPasteboard() -> NSPasteboard {
    let pasteboard = NSPasteboard(name: .init("ibudo-test-\(UUID().uuidString)"))
    addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
    return pasteboard
  }
}
