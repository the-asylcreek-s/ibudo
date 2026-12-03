import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testPaletteScopePresentsStashTargetsWithoutTheHistoryTabAndReportsChanges() async throws {
    let setup = try await makeCapturedStashRuntime()
    defer { try? FileManager.default.removeItem(at: setup.repo) }
    let context = setup.runtime.currentActionContext()
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.history, context: context),
      .succeeded)
    let model = try focusedGitModel(in: setup.runtime)
    let target = try XCTUnwrap(model.nativeStashTargets.first)
    XCTAssertEqual(
      setup.runtime.gitFocusedRepoRuntimeStore.selectPanelTab(.diff, context: context), .succeeded)
    XCTAssertNil(model.nativeStashTarget(id: target.id))

    model.setHistoryPresentedByPalette(true)
    XCTAssertEqual(model.nativeStashTarget(id: target.id), target)
    model.setHistoryPresentedByPalette(false)
    XCTAssertNil(model.nativeStashTarget(id: target.id))

    let revision = model.scopeData.revision
    model.resetNativePresentation()
    XCTAssertGreaterThan(model.scopeData.revision, revision)
  }
}
