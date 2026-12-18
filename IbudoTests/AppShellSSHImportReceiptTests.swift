import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@MainActor
final class AppShellSSHImportReceiptTests: XCTestCase {
  func testFailedReplacementPreservesTokenForUnconfirmedApply() async throws {
    let preview = acceptedPreview(count: 1, name: "test")
    let session = HeadlessImportTestSession(previews: [preview])
    let coordinator = headlessCoordinator(session)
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
    // 1,024 aliases carrying 1,024 four-byte characters each encode to well above the socket limit.
    let oversized = acceptedPreview(
      count: SSHImportLimits.maxAliases, name: String(repeating: "\u{1F600}", count: 1_024))
    let coordinator = headlessCoordinator(HeadlessImportTestSession(previews: [oversized]))
    let request = ActionRequest(id: "ssh.import_openssh_config.preview")
    let result = try await coordinator.previewAction(request, ActionContextSnapshot(), .none) { $0() }
    let response = LocalControlResponse.localControlDispatchResponse(requestID: "test", result: result)
    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.diagnosticCode, "ssh_import_preview_too_large")
    XCTAssertNil(response.data)
  }

  func testPreviewListsAliasesWithoutAPathAndApplyImportsOnlyNewOnes() async throws {
    let preview = SSHImportPreview(aliases: [
      alias("web1"), alias("old", imported: true),
    ])
    let session = HeadlessImportTestSession(previews: [preview])
    let coordinator = headlessCoordinator(session)
    let context = ActionContextSnapshot()
    let request = ActionRequest(id: "ssh.import_openssh_config.preview")
    let result = try await coordinator.previewAction(request, context, .none) { $0() }
    guard case .succeeded(let receipt) = result,
      case .string(let token)? = receipt.details["preview_token"],
      case .array(let candidates)? = receipt.details["candidates"]
    else { return XCTFail("Expected a preview token and candidates") }
    XCTAssertEqual(
      candidates,
      [
        .object([
          "alias": .string("web1"), "source_file": .string("/owner/.ssh/config"),
          "line": .number(1), "already_imported": .bool(false), "selected": .bool(true),
        ]),
        .object([
          "alias": .string("old"), "source_file": .string("/owner/.ssh/config"),
          "line": .number(1), "already_imported": .bool(true), "selected": .bool(false),
        ]),
      ])
    let apply = ActionRequest(
      id: "ssh.import_openssh_config.apply", payload: ["preview_token": .string(token)])
    _ = try await coordinator.applyAction(apply, context, .none) { $0() }
    let confirmed = await session.confirmedAliases
    XCTAssertEqual(confirmed, [["web1"]])
  }

  private func alias(_ name: String, imported: Bool = false)
    -> SSHImportAlias
  {
    SSHImportAlias(
      alias: name, sourceFile: "/owner/.ssh/config", line: 1, alreadyImported: imported)
  }

  private func acceptedPreview(count: Int, name: String) -> SSHImportPreview {
    SSHImportPreview(aliases: (0..<count).map { index in
      SSHImportAlias(
        alias: "\(index)-\(name)", sourceFile: name, line: index + 1, alreadyImported: false)
    })
  }

  private func headlessCoordinator(_ session: HeadlessImportTestSession) -> SSHImportCoordinator {
    SSHImportCoordinator(
      state: SSHImportPreviewState(),
      loadPreview: { SSHImportPreview(rootFailure: .unreadableRoot) },
      confirmAliases: { _ in .failure(.confirmationFailed) }, headlessSession: session)
  }

  func testCancelAndReopenRestoresUnconfirmedPreviewAndSelection() async throws {
    let preview = SSHImportPreview(aliases: [
      SSHImportAlias(alias: "web1", sourceFile: "/c", line: 1, alreadyImported: false),
      SSHImportAlias(alias: "db", sourceFile: "/c", line: 2, alreadyImported: false),
    ])
    let replies = ImportReceiptReplies()
    let state = SSHImportPreviewState()
    let loads = LoadCounter()
    let coordinator = SSHImportCoordinator(
      state: state,
      loadPreview: {
        await loads.increment()
        return preview
      },
      confirmAliases: { aliases in await replies.confirm(aliases) })
    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()
    state.setSelected("db", false)
    await state.confirm(using: coordinator.confirm)
    XCTAssertEqual(state.confirmationResult, .failure(.unconfirmed))
    state.setSelected("db", true)
    await state.confirm(using: coordinator.confirm)
    XCTAssertEqual(state.confirmationResult, .failure(.unconfirmed))
    coordinator.cancel()
    XCTAssertFalse(state.isPresented)

    _ = coordinator.beginImport()
    let firstLoadCount = await loads.count
    XCTAssertEqual(firstLoadCount, 1)
    XCTAssertEqual(state.preview, preview)
    XCTAssertEqual(state.selectedAliasList, ["web1"])
    XCTAssertEqual(state.confirmationResult, .failure(.unconfirmed))
    await state.confirm(using: coordinator.confirm)
    XCTAssertEqual(state.confirmationResult, .succeeded(importedCount: 1))
    XCTAssertFalse(state.isPresented)
    let selections = await replies.selections
    XCTAssertEqual(selections, [["web1"], ["web1", "db"], ["web1"]])
  }

  func testImportWhoseResultTheServerLostIsNotOfferedAgain() async throws {
    let preview = SSHImportPreview(aliases: [
      SSHImportAlias(alias: "web1", sourceFile: "/c", line: 1, alreadyImported: false)
    ])
    let replies = ImportReceiptReplies(failures: [.unconfirmed, .outcomeLost])
    let state = SSHImportPreviewState()
    let loads = LoadCounter()
    var refreshCount = 0
    let coordinator = SSHImportCoordinator(
      state: state,
      loadPreview: {
        await loads.increment()
        return preview
      },
      confirmAliases: { aliases in await replies.confirm(aliases) },
      refreshProfiles: { refreshCount += 1 })
    _ = coordinator.beginImport()
    await coordinator.waitForImportForTesting()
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
    let secondLoadCount = await loads.count
    XCTAssertEqual(secondLoadCount, 2)
  }
}

private actor LoadCounter {
  private(set) var count = 0
  func increment() { count += 1 }
}

private actor ImportReceiptReplies {
  private let failures: [SSHImportConfirmationFailureCode]
  private(set) var selections: [[String]] = []

  init(failures: [SSHImportConfirmationFailureCode] = [.unconfirmed, .unconfirmed]) {
    self.failures = failures
  }

  func confirm(_ aliases: [String]) -> SSHImportConfirmationResult {
    selections.append(aliases)
    return selections.count <= failures.count
      ? .failure(failures[selections.count - 1]) : .succeeded(importedCount: aliases.count)
  }
}

private actor HeadlessImportTestSession: HeadlessSSHImportSession {
  private var previews: [SSHImportPreview]
  private var unconfirmed = false
  private(set) var confirmedAliases: [[String]] = []

  init(previews: [SSHImportPreview]) { self.previews = previews }

  func load(validate: @Sendable (SSHImportPreview) throws -> Void) async throws
    -> SSHImportPreview
  {
    guard !previews.isEmpty else { throw ServerServiceError.disconnected }
    let preview = previews.removeFirst()
    try validate(preview)
    return preview
  }

  func confirm(aliases: [String]) async throws -> Int {
    confirmedAliases.append(aliases)
    if unconfirmed { return aliases.count }
    unconfirmed = true
    throw ServerServiceError.remote(code: "ssh_operation_unconfirmed", message: "Unconfirmed")
  }
}
