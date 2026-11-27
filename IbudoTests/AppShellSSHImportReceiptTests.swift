import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@MainActor
final class AppShellSSHImportReceiptTests: XCTestCase {
  func testFailedReplacementPreservesTokenForUnconfirmedApply() async throws {
    let preview = try acceptedPreview(count: 1, address: "test.invalid")
    let session = HeadlessImportTestSession(previews: [preview])
    let coordinator = try headlessCoordinator(session)
    let context = ActionContextSnapshot()
    let request = ActionRequest(id: "ssh.import_openssh_config.preview")
    let result = try await coordinator.previewAction(request, context, .none) { $0() }
    guard case .succeeded(let receipt) = result,
      case .string(let token)? = receipt.details["preview_token"]
    else { return XCTFail("Expected a preview token") }
    let apply = ActionRequest(
      id: "ssh.import_openssh_config.apply", payload: ["preview_token": .string(token)])
    let uncertain = try await coordinator.applyAction(apply, context, .none) { $0() }
    guard case .unavailable = uncertain else { return XCTFail("Expected unresolved apply") }
    let failed = try await coordinator.previewAction(request, context, .none) { $0() }
    guard case .unavailable = failed else { return XCTFail("Expected replacement preview failure") }

    let retry = try await coordinator.applyAction(apply, context, .none) { $0() }
    guard case .succeeded(let applied) = retry else { return XCTFail("Expected original token to resolve") }
    XCTAssertEqual(applied.details["imported_count"], .number(1))
  }

  func testOversizedPreviewReturnsDiagnosticWithoutIssuingToken() async throws {
    // 256 outcomes of 1,024 four-byte characters encode to about 1 MiB, above the socket limit.
    let oversized = try acceptedPreview(
      count: SSHImportLimits.maxPreviewOutcomes,
      address: String(repeating: "\u{1F600}", count: SSHProfileLimits.maxAddressLength))
    let coordinator = try headlessCoordinator(HeadlessImportTestSession(previews: [oversized]))
    let request = ActionRequest(id: "ssh.import_openssh_config.preview")
    let result = try await coordinator.previewAction(request, ActionContextSnapshot(), .none) { $0() }
    let response = LocalControlResponse.localControlDispatchResponse(requestID: "test", result: result)
    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.diagnosticCode, "ssh_import_preview_too_large")
    XCTAssertNil(response.data)
  }

  private func acceptedPreview(count: Int, address: String) throws -> SSHImportPreview {
    try SSHImportPreview(outcomes: (0..<count).map { index in
      let profile = try SSHProfile(
        displayName: "fixture-\(index)", address: address, createdAt: Date(), updatedAt: Date())
      return .accepted(try SSHImportAcceptedCandidate(profile: profile))
    })
  }

  private func headlessCoordinator(_ session: HeadlessImportTestSession) throws -> SSHImportCoordinator {
    let unavailable = try SSHImportPreview(rootFailure: .unreadableRoot)
    return SSHImportCoordinator(
      state: SSHImportPreviewState(), chooseConfig: { nil },
      loadPreview: { _ in unavailable },
      confirmProfiles: { _ in .failure(.confirmationFailed) }, headlessSession: session)
  }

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


private actor HeadlessImportTestSession: HeadlessSSHImportSession {
  private var previews: [SSHImportPreview]
  private var unconfirmed = false

  init(previews: [SSHImportPreview]) { self.previews = previews }

  func load(
    ownerPath: String?, validate: @Sendable (SSHImportPreview) throws -> Void
  ) async throws -> SSHImportPreview {
    guard !previews.isEmpty else { throw ServerServiceError.disconnected }
    let preview = previews.removeFirst()
    try validate(preview)
    return preview
  }

  func confirm(profiles: [SSHProfile], selection: SSHImportSelection) async throws -> Int {
    if unconfirmed { return profiles.count }
    unconfirmed = true
    throw ServerServiceError.remote(code: "ssh_operation_unconfirmed", message: "Unconfirmed")
  }
}
