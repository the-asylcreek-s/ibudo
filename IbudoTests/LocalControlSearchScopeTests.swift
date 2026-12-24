import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import os
import XCTest

@testable import IbudoAppShell

/// The local-control `search` read builds the file index only when asked for the Files scope.
@MainActor
final class LocalControlSearchScopeTests: XCTestCase {
  func testFilesScopeReturnsAddressedTerminalFilesAndUnscopedSearchNeverIndexes() async throws {
    let rootURL = try runtimeTemporaryDirectory()
    let directory = try LocalControlEndpointTestDirectory()
    defer {
      try? FileManager.default.removeItem(at: rootURL)
      try? FileManager.default.removeItem(at: directory.url)
    }
    try Data().write(to: rootURL.appendingPathComponent("NeedleFile.swift"))
    let store = LocalControlDiscoveryStore(
      candidates: [directory.url],
      discoveryRecordURL: directory.url.appendingPathComponent("endpoint.json"),
      currentUserID: Int(getuid()))
    let indexRuns = OSAllocatedUnfairLock(initialState: 0)
    let fixture = FilesRuntimeServices.localFixture
    let services = FilesRuntimeServices(
      preview: fixture.preview,
      tree: fixture.tree,
      index: { request in
        indexRuns.withLock { $0 += 1 }
        return await fixture.index(request)
      },
      watch: fixture.watch, server: nil)
    let profiles = SSHProfileRuntimeStore(loadProfiles: { [] })
    let defaultFactory = RuntimeLaunchBootstrap.defaultLocalControlEndpointFactory(
      discoveryStore: store, profileSearchRuntime: profiles)
    var endpoint: LocalControlEndpointRuntime?
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: services,
      configuration: nil,
      database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(),
      copyToPasteboard: { _ in },
      sshProfileSearchRuntime: profiles,
      localControlEndpointFactory: { a, b, c, d, e, f, g in
        let started = try defaultFactory(a, b, c, d, e, f, g)
        endpoint = started as? LocalControlEndpointRuntime
        return started
      })
    defer { runtime.sessionLifecycleRuntimeCoordinator.applicationWillTerminate() }
    let search = try XCTUnwrap(endpoint?.reads.search)
    var context = runtime.currentActionContext()
    context.deliveryTargetPane = PaneActionContext(
      id: "addressed", index: 0, kind: .terminal, title: "Terminal", localCWD: rootURL.path)

    let unscoped = try await search(RootSearchQuery("NeedleFile"), context, 10, nil)
    XCTAssertFalse(unscoped.contains { $0.kind == .file })
    XCTAssertEqual(indexRuns.withLock { $0 }, 0, "An unscoped search must not scan the folder.")

    let scoped = try await search(
      RootSearchQuery("NeedleFile"), context, 10, PaletteScopes.scope(id: "files"))
    XCTAssertEqual(scoped.map(\.title), ["NeedleFile.swift"])
    XCTAssertEqual(indexRuns.withLock { $0 }, 1)

    context.deliveryTargetPane = PaneActionContext(
      id: "unsearchable", index: 0, kind: .terminal, title: "Terminal",
      localCWD: rootURL.appendingPathComponent("missing").path)
    do {
      let rows = try await search(
        RootSearchQuery("NeedleFile"), context, 10, PaletteScopes.scope(id: "files"))
      XCTFail("A folder that was not searched must not answer with \(rows.count) matches")
    } catch is LocalControlSearchRefusal {}
  }
}
