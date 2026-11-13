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

  func testImportWhoseResultTheServerLostIsNotOfferedAgain() async throws {
    let profile = try SSHProfile(
      displayName: "warned", address: "host",
      supportedOptions: SSHProfileOptions(proxyCommand: "nc %h %p"),
      createdAt: Date(), updatedAt: Date())
    let preview = try SSHImportPreview(outcomes: [
      .warned(SSHImportWarnedCandidate(profile: profile, reasonCodes: [.proxyCommandExecution]))
    ])
    let replies = ImportReceiptReplies(failures: [.unconfirmed, .outcomeLost])
    let state = SSHImportPreviewState()
    var chooserCount = 0
    var refreshCount = 0
    let coordinator = SSHImportCoordinator(
      state: state,
      chooseConfig: {
        chooserCount += 1
        return URL(fileURLWithPath: "/owner/config")
      },
      loadPreview: { _ in preview },
      confirmProfiles: { profiles in await replies.confirm(profiles) },
      refreshProfiles: { refreshCount += 1 })
    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()
    state.setExecutableRiskAcknowledged(profile.id, acknowledged: true)
    XCTAssertTrue(state.setWarnedSelected(profile.id, selected: true))
    await state.confirm(using: coordinator.confirm)
    XCTAssertEqual(state.confirmationResult, .failure(.unconfirmed))
    await state.confirm(using: coordinator.confirm)
    XCTAssertEqual(
      state.confirmationFailureMessage,
      "The import could not be confirmed. Check your SSH profiles before importing again.")
    XCTAssertEqual(refreshCount, 1)
    await state.confirm(using: coordinator.confirm)
    XCTAssertEqual(state.confirmationResult, .failure(.outcomeLost))
    let confirmations = await replies.selections.count
    XCTAssertEqual(confirmations, 2)
    coordinator.cancel()

    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()
    XCTAssertEqual(chooserCount, 2)
  }
}

private actor ImportReceiptReplies {
  private let failures: [SSHImportConfirmationFailureCode]
  private(set) var selections: [[UUID]] = []

  init(failures: [SSHImportConfirmationFailureCode] = [.unconfirmed, .unconfirmed]) {
    self.failures = failures
  }

  func confirm(_ profiles: [SSHProfile]) -> SSHImportConfirmationResult {
    selections.append(profiles.map(\.id))
    return selections.count <= failures.count
      ? .failure(failures[selections.count - 1]) : .succeeded(importedCount: profiles.count)
  }
}
