import AppKit
import XCTest

@testable import IbudoAppShell

@MainActor
final class AppLifecycleLoggerTests: XCTestCase {
  func testMainWindowCloseIsHiddenInsteadOfDestroyed() {
    let recorder = InMemoryLifecycleRecorder()
    let appDelegate = AppDelegate(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
      styleMask: [.titled, .closable],
      backing: .buffered,
      defer: false
    )

    appDelegate.observeMainWindow(window)

    XCTAssertIdentical(window.delegate, appDelegate)
    XCTAssertFalse(appDelegate.windowShouldClose(window))
    XCTAssertEqual(recorder.events, [.mainWindowDidClose])
  }

  func testLaunchActivationCanBeSkippedForTestHost() {
    let recorder = InMemoryLifecycleRecorder()
    var configureMainMenuCount = 0
    let appDelegate = AppDelegate(
      recorder: recorder,
      shouldActivateApplication: { false },
      activateApplication: { XCTFail("Launch activation should be skipped") },
      configureMainMenu: { configureMainMenuCount += 1 }
    )

    appDelegate.applicationDidFinishLaunching(
      Notification(name: NSApplication.didFinishLaunchingNotification))

    XCTAssertEqual(recorder.events, [.appDidFinishLaunching])
    XCTAssertGreaterThanOrEqual(configureMainMenuCount, 1)
    let menu = mainMenu(titles: ["File", "Edit"])
    XCTAssertTrue(NativeMainMenuPolicy.removeFileMenu(from: menu))
    XCTAssertEqual(menu.items.map(\.title), ["Edit"])
  }

  func testRestoreMainWindowOrdersExistingWindowFront() {
    let recorder = InMemoryLifecycleRecorder()
    let appDelegate = AppDelegate(recorder: recorder)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )

    XCTAssertTrue(appDelegate.restoreMainWindow(from: [window]))
    XCTAssertTrue(window.isVisible)
  }

  func testRestoreMainWindowReportsMissingWindow() {
    let recorder = InMemoryLifecycleRecorder()
    let appDelegate = AppDelegate(recorder: recorder)

    XCTAssertFalse(appDelegate.restoreMainWindow(from: []))
  }

  func testReopenFallsBackToSystemHandlingWhenNoHiddenWindowExists() {
    let recorder = InMemoryLifecycleRecorder()
    let appDelegate = AppDelegate(recorder: recorder)

    XCTAssertTrue(
      appDelegate.shouldLetSystemHandleReopen(
        hasVisibleWindows: false,
        restoredMainWindow: false
      )
    )
  }
}

private func mainMenu(titles: [String]) -> NSMenu {
  let menu = NSMenu()
  for title in titles {
    menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
  }
  return menu
}
