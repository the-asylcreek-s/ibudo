import Foundation
import IbudoCore

public protocol LocalPortScanning: Sendable {
  func scan() async -> LocalPortSnapshot
}

/// The owning server performs discovery.
public struct ServerPortScanner: LocalPortScanning {
  private let client: ServerServiceClient
  private let isLocal: Bool
  private let expectedServerID: String?

  public init(client: ServerServiceClient, isLocal: Bool = false, expectedServerID: String? = nil) {
    self.client = client
    self.isLocal = isLocal
    self.expectedServerID = expectedServerID
  }

  public func scan() async -> LocalPortSnapshot {
    var host: PortHost?
    do {
      let response: ServerServiceResult<Scan>
      do {
        response = try await scanOnce(&host)
      } catch ServerServiceError.staleIdentity {
        // A restarted server rejects the cached identity once. Scanning only reads.
        response = try await scanOnce(&host)
      }
      let listeners = response.value.listeners
      return LocalPortSnapshot(
        status: listeners.isEmpty ? .empty : .ready, scannedAt: Date(), listeners: listeners,
        host: host)
    } catch {
      return LocalPortSnapshot(status: .unavailable, host: host)
    }
  }

  private func scanOnce(_ host: inout PortHost?) async throws -> ServerServiceResult<Scan> {
    let handshake = try await client.verifiedHandshake(expectedServerID: expectedServerID)
    host = PortHost(
      identity: handshake.cursor.identity, name: handshake.info.hostname, isLocal: isLocal)
    return try await client.execute(
      method: "ports.scan", payload: Empty(), identity: handshake.cursor.identity,
      timeout: 15, returning: Scan.self)
  }

  private struct Empty: Encodable, Sendable {}
  private struct Scan: Decodable, Sendable {
    let listeners: [LocalPortListener]
  }
}
