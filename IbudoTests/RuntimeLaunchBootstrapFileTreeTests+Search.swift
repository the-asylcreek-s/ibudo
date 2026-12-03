import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapFileTreeTests {
  func testFileSearchRuntimeResolvesSelectedFileTreeRootAndScansOnRequest() async throws {
    let directory = try runtimeTemporaryDirectory()
    let file = directory.appendingPathComponent("README.md")
    try "readme".write(to: file, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    do {
      _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
      let runtime = try RuntimeLaunchBootstrap.runtime(
        filesServices: .localFixture,
        configuration: nil,
        database: database,
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
        copyToPasteboard: { _ in },
        defaultTerminalCWD: directory.path
      )

      await runtime.reconcileFileTreeRuntimes()
      let tabID = runtime.workspaceTabStore.selectedTabID
      let fileTreeRoot = try XCTUnwrap(
        runtime.fileTreeRuntimeStore.model(for: tabID)?.state.rootContext)
      let resolved = runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID)
      XCTAssertEqual(resolved?.root.rootPath, fileTreeRoot.rootPath)
      XCTAssertEqual(resolved?.records, [], "Reconcile alone must not scan the root.")
      let snapshot = await waitForFileSearchSnapshot(runtime: runtime, tabID: tabID)

      XCTAssertEqual(snapshot?.root.rootPath, fileTreeRoot.rootPath)
      XCTAssertEqual(snapshot?.root.rootGeneration, fileTreeRoot.contextGeneration)
      XCTAssertEqual(snapshot?.records.map(\.relativePath), ["README.md"])
      runtime.fileSearchRuntimeStore.stop()
    }
    try? database.close()
    try? FileManager.default.removeItem(at: databaseURL)
  }

  func testFileTreePanelSearchQueryUpdatesSelectedRootSnapshot() async throws {
    let directory = try runtimeTemporaryDirectory()
    let readme = directory.appendingPathComponent("README.md")
    let hidden = directory.appendingPathComponent(".secret")
    try "readme".write(to: readme, atomically: true, encoding: .utf8)
    try "secret".write(to: hidden, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    do {
      _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
      let runtime = try RuntimeLaunchBootstrap.runtime(
        filesServices: .localFixture,
        configuration: nil,
        database: database,
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
        copyToPasteboard: { _ in },
        defaultTerminalCWD: directory.path
      )

      await runtime.reconcileFileTreeRuntimes()
      let tabID = runtime.workspaceTabStore.selectedTabID
      _ = await waitForFileSearchSnapshot(runtime: runtime, tabID: tabID)
      let identity = try XCTUnwrap(runtime.fileTreePanelPresentation().searchSnapshot?.identity)

      runtime.updateFileTreePanelSearchQuery(
        FileSearchQuery(rawText: "read", includeHidden: false, includeStaticNoise: false),
        expectedIdentity: identity
      )
      var snapshot = await waitForFileSearchQuerySnapshot(
        runtime: runtime,
        tabID: tabID,
        query: "read"
      )

      XCTAssertEqual(snapshot?.results.map(\.record.relativePath), ["README.md"])
      XCTAssertEqual(
        runtime.fileTreePanelSearchSnapshot()?.results.map(\.record.relativePath),
        [
          "README.md"
        ])
      XCTAssertEqual(runtime.fileTreePanelSearchSnapshot()?.query.rawText, "read")
      XCTAssertEqual(runtime.fileTreePanelSearchSnapshot()?.query.includeHidden, false)

      runtime.updateFileTreePanelSearchQuery(
        FileSearchQuery(rawText: "secret", includeHidden: false, includeStaticNoise: false),
        expectedIdentity: identity
      )
      snapshot = await waitForFileSearchQuerySnapshot(
        runtime: runtime, tabID: tabID, query: "secret")
      XCTAssertEqual(snapshot?.results.map(\.record.relativePath), [])

      runtime.updateFileTreePanelSearchQuery(
        FileSearchQuery(rawText: "secret", includeHidden: true, includeStaticNoise: false),
        expectedIdentity: identity
      )
      snapshot = await waitForFileSearchQuerySnapshot(
        runtime: runtime,
        tabID: tabID,
        query: "secret",
        includeHidden: true
      )
      XCTAssertEqual(snapshot?.results.map(\.record.relativePath), [])
      XCTAssertEqual(runtime.fileTreePanelSearchSnapshot()?.query.rawText, "secret")
      XCTAssertEqual(runtime.fileTreePanelSearchSnapshot()?.query.includeHidden, true)

      runtime.fileSearchRuntimeStore.stop()
    }
    try? database.close()
    try? FileManager.default.removeItem(at: databaseURL)
  }

  func testFileTreePanelSearchBoxRequestsTheIndexOnlyForAQuery() async throws {
    let directory = try runtimeTemporaryDirectory()
    try "readme".write(
      to: directory.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: directory) }
    let databaseURL = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
      .appendingPathExtension("sqlite")
    let database = try AppDatabase.open(at: databaseURL)
    do {
      _ = try MigrationRunner(migrations: DatabaseMigration.defaultMigrations).migrate(database)
      let runtime = try RuntimeLaunchBootstrap.runtime(
        filesServices: .localFixture,
        configuration: nil,
        database: database,
        runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
        copyToPasteboard: { _ in },
        defaultTerminalCWD: directory.path
      )

      await runtime.reconcileFileTreeRuntimes()
      let tabID = runtime.workspaceTabStore.selectedTabID
      let identity = try XCTUnwrap(runtime.fileTreePanelPresentation().searchSnapshot?.identity)

      runtime.updateFileTreePanelSearchQuery(FileSearchQuery(rawText: ""), expectedIdentity: identity)
      try await Task.sleep(for: .milliseconds(200))
      XCTAssertEqual(runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID)?.status, .idle)

      runtime.updateFileTreePanelSearchQuery(
        FileSearchQuery(rawText: "read"), expectedIdentity: identity)
      let snapshot = await waitForFileSearchQuerySnapshot(
        runtime: runtime, tabID: tabID, query: "read")
      XCTAssertEqual(snapshot?.results.map(\.record.relativePath), ["README.md"])
      runtime.fileSearchRuntimeStore.stop()
    }
    try? database.close()
    try? FileManager.default.removeItem(at: databaseURL)
  }

  func testFileTreePanelSearchQueryRequiresExactExpectedIdentity() async throws {
    let directory = try runtimeTemporaryDirectory()
    try "readme".write(
      to: directory.appendingPathComponent("README.md"),
      atomically: true,
      encoding: .utf8
    )
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      defaultTerminalCWD: directory.path
    )

    await runtime.reconcileFileTreeRuntimes()
    let tabID = runtime.workspaceTabStore.selectedTabID
    _ = await waitForFileSearchSnapshot(runtime: runtime, tabID: tabID)
    let identity = try XCTUnwrap(runtime.fileTreePanelPresentation().searchSnapshot?.identity)
    let staleIdentities = [
      FileTreePanelSearchIdentity(
        workspaceID: "stale-workspace",
        workspaceTabID: identity.workspaceTabID,
        rootPath: identity.rootPath,
        sourcePaneContentID: identity.sourcePaneContentID,
        rootGeneration: identity.rootGeneration
      ),
      FileTreePanelSearchIdentity(
        workspaceID: identity.workspaceID,
        workspaceTabID: "stale-tab",
        rootPath: identity.rootPath,
        sourcePaneContentID: identity.sourcePaneContentID,
        rootGeneration: identity.rootGeneration
      ),
      FileTreePanelSearchIdentity(
        workspaceID: identity.workspaceID,
        workspaceTabID: identity.workspaceTabID,
        rootPath: identity.rootPath + "/stale",
        sourcePaneContentID: identity.sourcePaneContentID,
        rootGeneration: identity.rootGeneration
      ),
      FileTreePanelSearchIdentity(
        workspaceID: identity.workspaceID,
        workspaceTabID: identity.workspaceTabID,
        rootPath: identity.rootPath,
        sourcePaneContentID: "stale-pane",
        rootGeneration: identity.rootGeneration
      ),
      FileTreePanelSearchIdentity(
        workspaceID: identity.workspaceID,
        workspaceTabID: identity.workspaceTabID,
        rootPath: identity.rootPath,
        sourcePaneContentID: identity.sourcePaneContentID,
        rootGeneration: identity.rootGeneration.next()
      ),
    ]

    for staleIdentity in staleIdentities {
      runtime.updateFileTreePanelSearchQuery(
        FileSearchQuery(rawText: "stale"),
        expectedIdentity: staleIdentity
      )
      XCTAssertEqual(runtime.fileTreePanelSearchSnapshot()?.query.normalizedText, "")
    }

    runtime.updateFileTreePanelSearchQuery(
      FileSearchQuery(rawText: "read"),
      expectedIdentity: identity
    )
    let snapshot = await waitForFileSearchQuerySnapshot(
      runtime: runtime,
      tabID: tabID,
      query: "read"
    )
    XCTAssertEqual(snapshot?.query.normalizedText, "read")
  }
}
