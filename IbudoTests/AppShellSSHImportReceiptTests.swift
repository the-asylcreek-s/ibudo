import IbudoAppShell
import IbudoCore
import XCTest

@MainActor
final class AppShellSSHImportReceiptTests: XCTestCase {
  func testCancelAndReopenRestoresUnconfirmedPreviewAndRiskAcknowledgement() async throws {
    let profile = try SSHProfile(
      displayName: "warned", address: "host",
      supportedOptions: SSHProfileOptions(proxyCommand: "nc %h %p"),
      createdAt: Date(), updatedAt: Date())
    let preview = try SSHImportPreview(outcomes: [
      .warned(SSHImportWarnedCandidate(profile: profile, reasonCodes: [.proxyCommandExecution]))
    ])
    let replies = ImportReceiptReplies()
    let state = SSHImportPreviewState()
    var chooserCount = 0
    let coordinator = SSHImportCoordinator(
      state: state,
      chooseConfig: {
        chooserCount += 1
        return URL(fileURLWithPath: "/owner/config")
      },
      loadPreview: { _ in preview },
      confirmProfiles: { profiles in await replies.confirm(profiles) })
    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()
    state.setExecutableRiskAcknowledged(profile.id, acknowledged: true)
    XCTAssertTrue(state.setWarnedSelected(profile.id, selected: true))
    await state.confirm(using: coordinator.confirm)
    XCTAssertEqual(state.confirmationResult, .failure(.unconfirmed))
    XCTAssertTrue(state.setWarnedSelected(profile.id, selected: false))
    await state.confirm(using: coordinator.confirm)
    XCTAssertEqual(state.confirmationResult, .failure(.unconfirmed))
    coordinator.cancel()
    XCTAssertNil(state.preview)

    _ = coordinator.beginImport()
    XCTAssertEqual(chooserCount, 1)
    XCTAssertEqual(state.preview, preview)
    XCTAssertEqual(state.warnedProfileIDs, [profile.id])
    XCTAssertEqual(state.acknowledgedExecutableRiskProfileIDs, [profile.id])
    XCTAssertEqual(state.confirmationResult, .failure(.unconfirmed))
    await state.confirm(using: coordinator.confirm)
    XCTAssertEqual(state.confirmationResult, .succeeded(importedCount: 1))
    XCTAssertNil(state.preview)
    let selections = await replies.selections
    XCTAssertEqual(selections, [[profile.id], [], [profile.id]])
  }
}

private actor ImportReceiptReplies {
  private(set) var selections: [[UUID]] = []
  func confirm(_ profiles: [SSHProfile]) -> SSHImportConfirmationResult {
    selections.append(profiles.map(\.id))
    return selections.count <= 2
      ? .failure(.unconfirmed) : .succeeded(importedCount: profiles.count)
  }
}
