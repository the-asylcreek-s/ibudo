import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testTreeSelectionPersistsWithoutRedeliveringOrEchoingRendererState() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "One.swift")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(
      with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"]))
    await harness.waitUntil { model.presentationState == .ready }
    try await Task.sleep(for: .milliseconds(50))
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    let renderCount = session.renderedDocuments.count
    let restoreCount = session.restoredHints.count
    let paneUpdateCount = session.changesPaneUpdates.count

    XCTAssertTrue(
      model.consumeRendererIntent(
        .selectFile(
          DiffFileSelectionIntent(
            path: try RepositoryRelativePath("Two.swift"), origin: .tree)),
        identity: harness.identity(generation: 1)))
    try await Task.sleep(for: .milliseconds(50))

    XCTAssertEqual(model.context.selectedFile, "Two.swift")
    XCTAssertEqual(session.renderedDocuments.count, renderCount)
    XCTAssertEqual(session.changesPaneUpdates.count, paneUpdateCount)
    XCTAssertEqual(session.restoredHints.count, restoreCount)
  }
}
