import Foundation
import IbudoCore

extension ServerSSHService {
  /// Upload receipts belong to the owner. This adapter never creates an SSH process.
  public func transferRequest(
    resource: ServerSSHConnectionResource, sessionID: String, method: String, payload: Data,
    beforeSubmit: (@Sendable () async throws -> Void)? = nil
  ) async throws -> Data {
    do {
      return try await performTransferRequest(
        resource: resource, sessionID: sessionID,
        method: method, payload: payload, beforeSubmit: beforeSubmit)
    } catch is ServerSSHExchangeError {
      throw SSHFileUploadError.unconfirmed
    } catch ServerServiceError.staleIdentity {
      throw SSHFileUploadError.staleSession
    } catch ServerServiceError.remote(let code, _) {
      switch code {
      case "source_changed": throw SSHFileUploadError.sourceChanged
      case "same_file": throw SSHFileUploadError.sameFile
      case "stale_generation": throw SSHFileUploadError.staleSession
      case "helper_unavailable": throw SSHFileUploadError.helperUnavailable
      default: throw SSHFileUploadError.remote(code)
      }

    }
  }

  private func performTransferRequest(
    resource: ServerSSHConnectionResource, sessionID: String,
    method: String, payload: Data, beforeSubmit: (@Sendable () async throws -> Void)?
  ) async throws -> Data {
    try await requireOwner(resource)
    let exchange = SSHProfileExchange(client: client, identity: resource.owner)
    if method == "ssh.copy.begin" {
      let request = try JSONDecoder().decode(ServerSSHCopyRequest.self, from: payload)
      guard
        request.destination == ServerSSHTransferSession(resource: resource, sessionID: sessionID)
      else {
        throw ServerServiceError.staleIdentity
      }
      let value = try await exchange.executeTransferBegin(
        method: method, payload: request, returning: ServerSSHUploadStatus.self,
        beforeSubmit: beforeSubmit
      ).value
      return try JSONEncoder().encode(value)
    }
    if Self.directUploadMethods.contains(method) {
      // The chunk is forwarded as received. Only the routing fields are read, and the body is
      // measured without decoding it.
      let route = try JSONDecoder().decode(UploadRoute.self, from: payload)
      guard route.connectionID == resource.connectionID, route.generation == resource.generation,
        route.sessionID == sessionID, route.decodedDataByteCount <= ServerSSHUploadRequest.maximumChunkBytes
      else { throw ServerServiceError.staleIdentity }
      let value = try await client.execute(
        method: method, encodedPayload: payload, identity: resource.owner,
        timeout: 30, returning: ServerSSHUploadStatus.self
      ).value
      return try JSONEncoder().encode(value)
    }
    let request = try JSONDecoder().decode(ServerSSHUploadRequest.self, from: payload)
    guard request.connectionID == resource.connectionID, request.generation == resource.generation,
      request.sessionID == sessionID, request.data.map({ $0.count <= ServerSSHUploadRequest.maximumChunkBytes }) ?? true
    else { throw ServerServiceError.staleIdentity }
    switch method {
    case "ssh.upload.begin":
      let value = try await exchange.executeTransferBegin(
        method: method, payload: request, returning: ServerSSHUploadStatus.self,
        beforeSubmit: beforeSubmit
      ).value
      return try JSONEncoder().encode(value)
    case "ssh.paste.create", "ssh.paste.cleanup", "ssh.paste.release":
      let value = try await exchange.execute(
        method: method, payload: request, returning: ServerSSHPasteDirectory.self
      ).value
      return try JSONEncoder().encode(value)
    case "ssh.upload.home":
      struct Home: Codable, Sendable { let home: String }
      let value = try await exchange.execute(
        method: method, payload: request, returning: Home.self
      ).value
      return try JSONEncoder().encode(value)
    default:
      throw ServerServiceError.unsupported
    }
  }

  private static let directUploadMethods: Set<String> = [
    "ssh.upload.status", "ssh.upload.append", "ssh.upload.commit", "ssh.upload.cancel",
    "ssh.upload.release",
  ]
}

private struct UploadRoute: Decodable {
  let connectionID: String
  let generation: String
  let sessionID: String
  private let data: String?

  /// Base64 length arithmetic, so a megabyte chunk is not decoded just to be measured.
  var decodedDataByteCount: Int {
    guard let data else { return 0 }
    let padding = data.hasSuffix("==") ? 2 : data.hasSuffix("=") ? 1 : 0
    return data.utf8.count / 4 * 3 - padding
  }
}
