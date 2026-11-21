import Foundation
import IbudoCore

public struct ServerSSHImportPreview: Sendable {
  public let operationID: String
  public let preview: SSHImportPreview
  public let cursor: ServerChangeCursor
}

extension ServerSSHService {
  /// Paths are on the owning server. Omitting one reads its ~/.ssh/config.
  public func previewImport(ownerPath: String? = nil) async throws -> ServerSSHImportPreview {
    let exchange = try await SSHProfileExchange(client: client, identity: identity())
    let receipt = try await exchange.submit(
      method: "ssh.import.preview", payload: ImportPreviewRequest(path: ownerPath))
    let result = try await exchange.result(
      receipt, returning: SSHImportPreview.self, releaseResult: false, readOnly: true)
    return ServerSSHImportPreview(
      operationID: receipt.id, preview: result.value, cursor: result.cursor)
  }

  public func importPreviewResult(operationID: String) async throws -> ServerSSHImportPreview {
    let exchange = try await SSHProfileExchange(client: client, identity: identity())
    let receipt = try await exchange.receipt(id: operationID)
    let result = try await exchange.result(
      receipt, returning: SSHImportPreview.self, releaseResult: false)
    return ServerSSHImportPreview(
      operationID: receipt.id, preview: result.value, cursor: result.cursor)
  }

  public func confirmImport(_ preview: ServerSSHImportPreview, selection: SSHImportSelection)
    async throws -> [SSHProfile]
  {
    let owner = try await identity()
    guard owner == preview.cursor.identity else { throw ServerServiceError.staleIdentity }
    let exchange = SSHProfileExchange(client: client, identity: owner)
    let result = try await exchange.execute(
      method: "ssh.import.commit",
      payload: ImportCommitRequest(previewID: preview.operationID, selection: selection),
      returning: ImportCommitReply.self)
    let profiles = try await resolveImportReply(result.value, exchange: exchange)
    await exchange.release(preview.operationID)
    return profiles
  }

  public func discardImport(_ preview: ServerSSHImportPreview) async throws {
    let owner = try await identity()
    guard owner == preview.cursor.identity else { throw ServerServiceError.staleIdentity }
    await SSHProfileExchange(client: client, identity: owner).release(preview.operationID)
  }

  public func importResult(operationID: String) async throws -> [SSHProfile] {
    try await importResult(operationID: operationID, releaseResult: true)
  }

  func importResult(operationID: String, releaseResult: Bool) async throws -> [SSHProfile] {
    let exchange = try await SSHProfileExchange(client: client, identity: identity())
    let reply = try await exchange.result(
      exchange.receipt(id: operationID), returning: ImportCommitReply.self, releaseResult: releaseResult
    ).value
    return try await resolveImportReply(reply, exchange: exchange, releaseResult: releaseResult)
  }
  private func resolveImportReply(
    _ reply: ImportCommitReply, exchange: SSHProfileExchange, releaseResult: Bool = true
  ) async throws -> [SSHProfile] {
    guard let originalID = reply.confirmationOperationID else { return reply.profiles }
    let receipt: ServerSSHProfileOperationReceipt
    do { receipt = try await exchange.receipt(id: originalID) } catch {
      throw ServerSSHExchangeError.unconfirmed(operationID: originalID)
    }
    guard receipt.state == "completed" else {
      throw ServerSSHExchangeError.unconfirmed(operationID: originalID)
    }
    let original = try await exchange.result(
      receipt, returning: ImportCommitReply.self, releaseResult: releaseResult
    ).value
    guard original.confirmationOperationID == nil else { throw ServerServiceError.invalidResponse }
    return original.profiles
  }

}

private struct ImportPreviewRequest: Encodable, Sendable { let path: String? }
private struct ImportCommitRequest: Encodable, Sendable {
  let previewID: String
  let selection: SSHImportSelection
}
private struct ImportCommitReply: Decodable, Sendable {
  let profiles: [SSHProfile]
  let confirmationOperationID: String?
}
