import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class ChangesPaneViewTests: XCTestCase {
  func testToolbarExposesCapturedRepositoryModesRefreshAndRailToggle() {
    let model = ChangesPaneViewModel(
      repositoryLabel: "captured-repo",
      selectedMode: .workingTreeCombined,
      isFileRailVisible: true,
      state: .ready,
      failureMessage: nil)

    XCTAssertEqual(model.repositoryLabel, "captured-repo")
    XCTAssertEqual(model.availableModes, ChangesPaneDiffMode.allCases)
    XCTAssertTrue(model.canRefresh)
    XCTAssertEqual(model.fileRailToggleLabel, "Hide Files")
  }

  func testStatusCopyCoversRequiredShellStates() {
    XCTAssertEqual(ChangesPaneViewState.loading.statusText, "Loading changes…")
    XCTAssertEqual(ChangesPaneViewState.clean.statusText, "No changes")
    XCTAssertEqual(ChangesPaneViewState.ready.statusText, "Changes ready")
    XCTAssertEqual(ChangesPaneViewState.refreshing.statusText, "Refreshing changes…")
    XCTAssertEqual(ChangesPaneViewState.pending.statusText, "Updating file…")
    XCTAssertEqual(ChangesPaneViewState.unavailable.statusText, "Repository unavailable")
    XCTAssertEqual(ChangesPaneViewState.failure.statusText, "Refresh failed")
    XCTAssertEqual(ChangesPaneViewState.degraded.statusText, "Renderer degraded")
    XCTAssertTrue(ChangesPaneViewState.unavailable.showsRetry)
    XCTAssertTrue(ChangesPaneViewState.failure.showsRetry)
    XCTAssertTrue(ChangesPaneViewState.degraded.showsRetry)
  }
}
