import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapChangesPaneTests {
  func testNativeFileActivationWaitsForContentAndRepeatsWithoutPaneRedelivery() async throws {
    let harness = ChangesPaneRuntimeHarness()
    let model = harness.makeModel(repoRoot: "/captured/repo", selectedFile: "One.swift")
    defer {
      model.cancel()
      harness.cancelAll()
    }

    model.activateFile("Two.swift")
    XCTAssertEqual(model.context.selectedFile, "Two.swift")

    model.load()
    await harness.waitForAcquisitionCount(1)
    harness.completeNext(
      with: harness.snapshot(generation: 1, paths: ["One.swift", "Two.swift"]))
    await harness.waitUntil {
      model.presentationState == .ready
        && harness.sessionFactory.sessions.first?.activatedFileIDs == ["file-1-1"]
    }
    let session = try XCTUnwrap(harness.sessionFactory.sessions.first)
    let paneUpdateCount = session.changesPaneUpdates.count

    model.activateFile("Two.swift")
    await harness.waitUntil { session.activatedFileIDs.count == 2 }

    XCTAssertEqual(session.activatedFileIDs, ["file-1-1", "file-1-1"])
    XCTAssertEqual(session.changesPaneUpdates.count, paneUpdateCount)
  }

  func testExplicitFileSelectionActivatesAndReselectsWithoutRedeliveringRendererState() async throws {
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
    XCTAssertTrue(session.activatedFileIDs.isEmpty)

    XCTAssertTrue(
      model.consumeRendererIntent(
        .selectFile(
          DiffFileSelectionIntent(
            path: try RepositoryRelativePath("Two.swift"), origin: .tree)),
        identity: harness.identity(generation: 1)))
    await harness.waitUntil { session.activatedFileIDs.count == 1 }
    XCTAssertTrue(model.selectFile(try RepositoryRelativePath("Two.swift"), origin: .native))
    await harness.waitUntil { session.activatedFileIDs.count == 2 }

    XCTAssertEqual(session.activatedFileIDs, ["file-1-1", "file-1-1"])
    XCTAssertEqual(model.context.selectedFile, "Two.swift")
    XCTAssertEqual(session.renderedDocuments.count, renderCount)
    XCTAssertEqual(session.changesPaneUpdates.count, paneUpdateCount)
    XCTAssertEqual(session.restoredHints.count, restoreCount)
  }
}
