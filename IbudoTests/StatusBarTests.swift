import AppKit
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class StatusBarTests: XCTestCase {
  func testHostedStatusBarKeepsSidebarControlsAccessible() {
    var selectedMode: RightSidebarModeID?
    let host = NSHostingView(
      rootView: StatusBarView(
        modes: RightSidebarModeDescriptor.defaultModes,
        activeMode: nil,
        selectMode: { selectedMode = $0.id }
      ))
    host.frame = NSRect(x: 0, y: 0, width: 420, height: 28)
    host.layoutSubtreeIfNeeded()

    XCTAssertNotNil(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    XCTAssertEqual(
      host.rootView.modes.map { $0.label },
      ["Files", "Git", "Snippets", "Ports", "Activity", "SSH"]
    )
    host.rootView.selectMode(RightSidebarModeDescriptor.defaultMode)
    XCTAssertEqual(selectedMode, .files)
  }
}
