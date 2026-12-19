import Foundation
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapBrowserTests {
  private func liveRuntime() throws -> IbudoRuntime {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let configuration = try ConfigurationBootstrapper(
      pathResolver: .testing(configRootURL: root)
    ).bootstrap()
    return try Self.runtime(configuration: configuration)
  }

  func testBrowserOpenURLFollowsAReloadedSearchEngine() async throws {
    let runtime = try liveRuntime()
    let owner = try XCTUnwrap(runtime.settingsConfiguration)
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    let request = ActionRequest(id: "browser.open_url", payload: ["url": .string("search terms")])

    _ = try await runtime.dispatchBrowserOpen(request, context: context)
    let reloaded = await owner.save(.searchEngine, value: "google", expected: try owner.source())
    XCTAssertTrue(reloaded)
    _ = try await runtime.dispatchBrowserOpen(
      request, context: runtime.currentActionContext(focusedWindowID: "window-1"))

    XCTAssertEqual(
      runtime.browserPanes().compactMap { $0.browserContext?.currentURL?.absoluteString },
      [
        "https://duckduckgo.com/?q=search%20terms",
        "https://www.google.com/search?q=search%20terms",
      ])
  }

  func testLeaderReloadReachesTheLiveKeymapAndKeepsOtherReloadHooks() async throws {
    let runtime = try liveRuntime()
    let owner = try XCTUnwrap(runtime.settingsConfiguration)
    var laterHookRuns = 0
    let installed = owner.didReload
    owner.didReload = {
      installed?($0)
      laterHookRuns += 1
    }
    let routing = runtime.commandRoutingRuntime
    XCTAssertNotEqual(routing.shortcutMap.configuredLeader?.shortcut, Shortcut("ctrl-."))

    let saved = await owner.save(.leader, value: "ctrl-.", expected: try owner.source())
    XCTAssertTrue(saved)
    let savedTimeout = await owner.save(.leaderTimeout, value: "900", expected: try owner.source())
    XCTAssertTrue(savedTimeout)

    // A copy taken before the reload sees the new leader through the shared state.
    XCTAssertEqual(
      routing.shortcutMap.configuredLeader,
      ConfiguredLeaderShortcut(shortcut: Shortcut("ctrl-."), timeoutMilliseconds: 900))
    XCTAssertEqual(laterHookRuns, 2)
  }
}
