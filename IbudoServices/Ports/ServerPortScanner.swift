import Foundation
import IbudoCore

public protocol LocalPortScanning: Sendable {
  /// Lists `target`'s host, or the owning server without one.
  func scan(_ target: PortScanTarget?) async -> LocalPortSnapshot
}

/// The owning server performs discovery, through the remote helper for an SSH host.
public struct ServerPortScanner: LocalPortScanning {
  private let client: ServerServiceClient
  private let isLocal: Bool
  private let expectedServerID: String?

  public init(client: ServerServiceClient, isLocal: Bool = false, expectedServerID: String? = nil) {
    self.client = client
    self.isLocal = isLocal
    self.expectedServerID = expectedServerID
  }

  public func scan(_ target: PortScanTarget?) async -> LocalPortSnapshot {
    if let target { return await scanSSHHost(target) }
    return await scanOwner()
  }

  private func scanOwner() async -> LocalPortSnapshot {
    var host: PortHost?
    do {
      let response: ServerServiceResult<Scan>
      do {
        response = try await scanOnce(&host)
      } catch ServerServiceError.staleIdentity {
        // A restarted server rejects the cached identity once. Scanning only reads.
        response = try await scanOnce(&host)
      }
      return listed(response.value.listeners, host: host)
    } catch {
      return LocalPortSnapshot(status: .unavailable, host: host)
    }
  }

  private func scanSSHHost(_ target: PortScanTarget) async -> LocalPortSnapshot {
    guard target.connected, let resource = target.resource else {
      return LocalPortSnapshot(status: .notConnected, target: target)
    }
    guard let sessionID = target.sessionID else {
      return LocalPortSnapshot(status: .helperNotReady, target: target)
    }
    do {
      let response = try await client.execute(
        method: "ssh.ports.scan", payload: SSHToolRequest(resource, sessionID),
        identity: resource.owner, timeout: 15, returning: Scan.self)
      return listed(response.value.listeners, target: target)
    } catch ServerServiceError.remote(let code, _) {
      let status: LocalPortScanStatus =
        switch code {
        case "stale_generation": .notConnected
        case "helper_unavailable", "stale_session": .helperNotReady
        case "unsupported_method": .helperOutdated
        default: .unavailable
        }
      return LocalPortSnapshot(status: status, target: target)
    } catch {
      return LocalPortSnapshot(status: .unavailable, target: target)
    }
  }

  private func listed(
    _ listeners: [LocalPortListener], host: PortHost? = nil, target: PortScanTarget? = nil
  ) -> LocalPortSnapshot {
    LocalPortSnapshot(
      status: listeners.isEmpty ? .empty : .ready, scannedAt: Date(), listeners: listeners,
      host: host, target: target)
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
