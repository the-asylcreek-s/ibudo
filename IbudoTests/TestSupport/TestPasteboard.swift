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

  /// For tests that paste through a real Ghostty view, which reads `NSPasteboard.general` itself.
  /// Puts back every representation that has data once the test ends, whatever the clipboard held.
  @MainActor
  func backUpGeneralPasteboard(_ pasteboard: NSPasteboard = .general) {
    let saved = (pasteboard.pasteboardItems ?? []).map { item in
      item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
    }
    addTeardownBlock { @MainActor in
      pasteboard.clearContents()
      let items = saved.map { entries in
        let item = NSPasteboardItem()
        for (type, data) in entries { item.setData(data, forType: type) }
        return item
      }
      if !items.isEmpty { pasteboard.writeObjects(items) }
    }
  }
}
