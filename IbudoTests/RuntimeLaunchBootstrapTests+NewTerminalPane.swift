import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testUUIDPaneContentIDGeneratorNamesFreshLaunchPanes() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: Self.migratedDatabase(),
      runtimeTraceRecorder: Self.testTraceRecorder(),
      copyToPasteboard: { _ in },
      paneContentIDGenerator: .uuid()
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    XCTAssertNotNil(
      runtime.workspaceTabStore.splitTestPane(
        from: try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first?.id),
        surface: surface))

    let paneIDs = try XCTUnwrap(runtime.workspaceTabStore.selectedTab).paneContents.map(\.id.rawValue)
    XCTAssertEqual(paneIDs.count, 2)
    XCTAssertEqual(Set(paneIDs).count, 2)
    XCTAssertTrue(paneIDs.allSatisfy { UUID(uuidString: $0) != nil }, "\(paneIDs)")
  }
}
