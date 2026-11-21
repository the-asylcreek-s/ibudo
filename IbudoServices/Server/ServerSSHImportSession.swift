import Foundation
import IbudoCore

/// Retains the owner's preview and resolves an uncertain confirmation without reimporting.
public actor ServerSSHImportSession {
  private let service: ServerSSHService
  private var preview: ServerSSHImportPreview?
  private var pendingReceiptID: String?
  private var pendingSelection: SSHImportSelection?
  private var isConfirming = false
  private var generation = 0
  private var loadingGeneration: Int?

  public init(service: ServerSSHService) { self.service = service }

  public func load(
    ownerPath: String?, validate: @Sendable (SSHImportPreview) throws -> Void = { _ in }
  ) async throws -> SSHImportPreview {
    guard !isConfirming else { throw Self.unconfirmed }
    generation += 1
    let current = generation
    loadingGeneration = current
    defer {
      if loadingGeneration == current { loadingGeneration = nil }
    }
    let loaded = try await service.previewImport(ownerPath: ownerPath)
    do {
      try validate(loaded.preview)
      try Task.checkCancellation()
      guard generation == current else { throw CancellationError() }
      if pendingReceiptID != nil {
        // Settle the old receipt only after confirming that its replacement is usable.
        _ = try await pendingResult()
        guard generation == current else { throw CancellationError() }
      }
    } catch {
      try? await service.discardImport(loaded)
      throw error
    }
    let previous = preview
    preview = loaded
    pendingReceiptID = nil
    pendingSelection = nil
    if let previous { try? await service.discardImport(previous) }
    return loaded.preview
  }

  public func confirm(profiles: [SSHProfile], selection: SSHImportSelection) async throws -> Int {
    guard !isConfirming, loadingGeneration == nil, let preview,
      preview.preview.confirmationProfiles(selection: selection) == profiles
    else { throw ServerServiceError.invalidResponse }
    isConfirming = true
    defer { isConfirming = false }
    try Task.checkCancellation()
    let result: [SSHProfile]
    if pendingReceiptID != nil {
      guard pendingSelection == selection else { throw Self.unconfirmed }
      guard let settled = try await pendingResult() else {
        self.preview = nil
        pendingReceiptID = nil
        pendingSelection = nil
        throw ServerServiceError.remote(
          code: "ssh_operation_outcome_lost",
          message: "The server no longer has the result of this import.")
      }
      result = settled
      try? await service.discardImport(preview)
    } else {
      do {
        result = try await service.confirmImport(preview, selection: selection)
      } catch ServerSSHExchangeError.unconfirmed(let operationID) {
        pendingReceiptID = operationID
        pendingSelection = selection
        throw Self.unconfirmed
      }
    }
    self.preview = nil
    pendingReceiptID = nil
    pendingSelection = nil
    return result.count
  }

  /// The pending import's result, or nil once the server cannot answer for it.
  /// A receipt dies with the server run that issued it and expires after ten
  /// minutes, and holding a dead one would block every later import.
  private func pendingResult() async throws -> [SSHProfile]? {
    guard let preview, let pendingReceiptID else { return nil }
    do {
      guard try await service.identity() == preview.cursor.identity else { return nil }
      return try await service.importResult(operationID: pendingReceiptID)
    } catch ServerServiceError.remote(let code, _) where code != "operation_pending" {
      return nil
    } catch {
      throw Self.unconfirmed
    }
  }

  public func cancel() async {
    generation += 1
    // An accepted import remains queryable even if its sheet is dismissed.
    guard !isConfirming, pendingReceiptID == nil else { return }
    let previous = preview
    preview = nil
    if let previous { try? await service.discardImport(previous) }
  }

  private static var unconfirmed: ServerServiceError {
    .remote(
      code: "ssh_operation_unconfirmed",
      message: "The import is unconfirmed. Check its original receipt before importing again.")
  }
}
