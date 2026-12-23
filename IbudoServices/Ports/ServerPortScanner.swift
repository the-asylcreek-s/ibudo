import Foundation
import IbudoCore

public protocol LocalPortScanning: Sendable {
  func scan(requestID: LocalPortRequestID?, generation: Int) async -> LocalPortSnapshot
}

/// Keeps native parsing and presentation while the owning server performs discovery.
public struct ServerPortScanner: LocalPortScanning {
  private let client: ServerServiceClient
  private let isLocal: Bool
  private let expectedServerID: String?

  public init(client: ServerServiceClient, isLocal: Bool = false, expectedServerID: String? = nil) {
    self.client = client
    self.isLocal = isLocal
    self.expectedServerID = expectedServerID
  }

  public func scan(requestID: LocalPortRequestID?, generation: Int) async -> LocalPortSnapshot {
    var host: PortHost?
    do {
      let scannedAt = Date()
      let response: ServerServiceResult<Scan>
      do {
        response = try await scanOnce(&host)
      } catch ServerServiceError.staleIdentity {
        // A restarted server rejects the cached identity once. Scanning only reads.
        response = try await scanOnce(&host)
      }
      let parsed = await LocalPortScanner(
        processRunner: CapturedResults(scan: response.value), now: { scannedAt }
      )
      .scan(requestID: requestID, generation: generation)
      return LocalPortSnapshot(
        requestID: parsed.requestID, generation: parsed.generation, status: parsed.status,
        scannedAt: parsed.scannedAt, listeners: parsed.listeners, freshness: parsed.freshness,
        diagnostics: parsed.diagnostics, host: host)
    } catch {
      let cancelled = Task.isCancelled || error is CancellationError
      return LocalPortSnapshot(
        requestID: requestID, generation: generation, status: cancelled ? .cancelled : .unavailable,
        scannedAt: Date(),
        diagnostics: [
          LocalPortDiagnostic(
            code: cancelled ? .portsScanCancelled : .portsScanUnavailable,
            message: cancelled
              ? "Port scan cancelled." : "The owning server is unavailable. Refresh to retry.")
        ],
        host: host)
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
    let listeners: LocalPortProcessResult
    let processes: LocalPortProcessResult
  }
  private struct CapturedResults: LocalPortProcessRunning {
    let scan: Scan
    func run(_ invocation: LocalPortProcessInvocation) async -> LocalPortProcessResult {
      if Task.isCancelled { return .cancelled() }
      return invocation.executablePath == "/usr/sbin/lsof" ? scan.listeners : scan.processes
    }
  }
}
