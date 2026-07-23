import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSHRemoteCWDSetupGuideTests: XCTestCase {
  func testPresentationUsesCapturedProfileAndClearsCompetingPresentations() throws {
    let profile = try SSHProfileEditableDraft(
      displayName: "Lasyl Book",
      address: "lasyl-book",
      username: "asyl",
      port: 2222
    ).makeProfile(
      id: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!,
      profileRevision: 7,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
    let snapshot = SSHRemoteCWDSetupProfileSnapshot(profile: profile)
    let state = SSHProfilesPanelState()

    state.present(.remoteCWDSetup(snapshot), matching: profile)

    XCTAssertEqual(state.remoteCWDSetupGuide?.profile, snapshot)
    XCTAssertEqual(state.remoteCWDSetupGuide?.profile.endpoint, "asyl@lasyl-book:2222")
    XCTAssertNil(state.editor)
    XCTAssertNil(state.invalidProfileReview)
  }

  func testOpeningAnotherPresentationClearsSetupGuide() throws {
    let profile = try SSHProfile(
      displayName: "Lasyl Book",
      address: "lasyl-book",
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
    let state = SSHProfilesPanelState()
    state.present(
      .remoteCWDSetup(SSHRemoteCWDSetupProfileSnapshot(profile: profile)),
      matching: profile
    )

    state.present(.create, matching: nil)

    XCTAssertNil(state.remoteCWDSetupGuide)
    XCTAssertNotNil(state.editor)
  }
}
