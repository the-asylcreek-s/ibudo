import AppKit
import IbudoCommands
import IbudoStorage
import XCTest

/// The Keybindings page over the running keymap.
@MainActor
final class KeybindingsPageTests: SettingsViewTestCase {
  private static let newTab = "keybinding.workspace_tab.create|Workspace|cmd-t"
  private static let splitDown = "keybinding.pane.split_down|Pane|cmd-e"
  private let recorder = ComposerRuntimeLifecycleRecorder()

  func testRowsShowTheRunningKeymap() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    try writeKeymap(#"[{"context": "Pane", "bindings": {"cmd-e": "pane.split_down"}}]"#)
    _ = await owner.reloadFiles()
    let page = try await settingsPage(.keybindings, routing: try runningRouting())
    defer { page.window.close() }
    let elements = page.elements()

    XCTAssertEqual(words(elements[Self.newTab]), "New Tab, Everywhere, Command T")
    XCTAssertEqual(words(elements[Self.splitDown]), "Split Down, Panes, Command E")
    XCTAssertNotNil(elements["settings.keybindings.filter"])
    XCTAssertNotNil(elements["settings.keybindings.search"])
  }

  func testAnOpenPageFollowsAFileSavedOutside() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let page = try await settingsPage(.keybindings, routing: try runningRouting())
    defer { page.window.close() }
    XCTAssertNil(page.elements()[Self.splitDown])

    try writeKeymap(#"[{"context": "Pane", "bindings": {"cmd-e": "pane.split_down"}}]"#)
    _ = await owner.reloadFiles()
    let deadline = ContinuousClock.now + .seconds(2)
    while page.elements()[Self.splitDown] == nil && ContinuousClock.now < deadline {
      page.window.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(5))
    }

    XCTAssertEqual(words(page.elements()[Self.splitDown]), "Split Down, Panes, Command E")
  }

  func testSearchAfterDraggingTheScrollBarShowsItsRows() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let navigation = SettingsNavigationModel()
    let page = try await settingsPage(
      .keybindings, routing: try runningRouting(), navigation: navigation, height: 600)
    defer { page.window.close() }
    let scrollView = try XCTUnwrap(listScrollView(in: try XCTUnwrap(page.window.contentView)))
    // A scroll bar moves the clip view itself, without a scroll event.
    scrollView.contentView.scroll(to: NSPoint(x: 0, y: 1500))
    scrollView.reflectScrolledClipView(scrollView.contentView)
    try await waitUntil { page.elements()[Self.newTab] == nil }

    navigation.keybindingSearch = "new tab"
    try await waitUntil { page.elements()[Self.newTab] != nil }
  }

  func testABrokenFileKeepsTheList() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let routing = try runningRouting()
    try writeKeymap("not JSON")
    _ = await owner.reloadFiles()
    let page = try await settingsPage(.keybindings, routing: routing)
    defer { page.window.close() }

    XCTAssertNotNil(page.elements()[Self.newTab])
    XCTAssertTrue(
      texts(page.window).contains(
        "Not loaded. ibùdó uses the last valid values, or the defaults."))
    XCTAssertTrue(
      texts(page.window).contains(
        "The keymap file has a mistake. Fix it to change keybindings here."))
  }

  func testAMissingFileListsTheDefaults() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    try FileManager.default.removeItem(at: owner.current.paths.keymapURL)
    _ = await owner.reloadFiles()
    let page = try await settingsPage(.keybindings, routing: try runningRouting())
    defer { page.window.close() }

    XCTAssertNotNil(page.elements()[Self.newTab])
    XCTAssertTrue(texts(page.window).contains("Create Default File"))
  }

  private func listScrollView(in view: NSView) -> NSScrollView? {
    let found = view.subviews.compactMap { ($0 as? NSScrollView) ?? listScrollView(in: $0) }
    return found.max { height($0) < height($1) }
  }

  private func height(_ scrollView: NSScrollView) -> CGFloat {
    scrollView.documentView?.frame.height ?? 0
  }

  private func waitUntil(line: UInt = #line, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition() && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(condition(), line: line)
  }

  /// A routing runtime that reloads with the configuration, as the app's does.
  private func runningRouting() throws -> CommandRoutingRuntime {
    let routing = try CommandRoutingLaunchBootstrap.runtime(configuration: owner.current)
    owner.didReload = { [recorder] in
      CommandRoutingLaunchBootstrap.reloadKeymap(routing, configuration: $0, recorder: recorder)
    }
    return routing
  }

  private func writeKeymap(_ text: String) throws {
    try Data(text.utf8).write(to: owner.current.paths.keymapURL)
  }

  /// A text's words are its value.
  private func words(_ element: Any?) -> String? {
    (element as? NSObject).flatMap(accessibilityText)
  }

  private func texts(_ window: NSWindow) -> [String] {
    guard let content = window.contentView else { return [] }
    return accessibilityTree(content).flatMap {
      [$0.accessibilityLabel?(), ($0 as? NSObject).flatMap(accessibilityText)].compactMap { $0 }
    }
  }
}
