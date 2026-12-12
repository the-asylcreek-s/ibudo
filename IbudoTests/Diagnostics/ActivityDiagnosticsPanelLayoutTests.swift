import AppKit
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class ActivityDiagnosticsPanelLayoutTests: XCTestCase {
  func testNavigationTabsStayAtTopWhenPanelHasNoGreedyContent() throws {
    let host = NSHostingView(
      rootView: ActivityDiagnosticsPanelView(
        makeController: { ActivityDiagnosticsPanelController() }, unavailable: true))
    host.frame = NSRect(x: 0, y: 0, width: 280, height: 700)
    host.layoutSubtreeIfNeeded()

    let tabs = try XCTUnwrap(segmentedControl(in: host, identifier: "activity.navigation"))
    let frame = host.convert(tabs.bounds, from: tabs)
    let distanceFromTop = host.isFlipped ? frame.minY : host.bounds.maxY - frame.maxY

    XCTAssertLessThan(distanceFromTop, host.bounds.height / 4)
  }

  private func segmentedControl(in view: NSView, identifier: String) -> NSSegmentedControl? {
    if let control = view as? NSSegmentedControl, control.accessibilityIdentifier() == identifier {
      return control
    }
    for subview in view.subviews {
      if let found = segmentedControl(in: subview, identifier: identifier) { return found }
    }
    return nil
  }
}
