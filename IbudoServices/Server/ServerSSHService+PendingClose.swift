import Foundation
import IbudoCore

extension ServerSSHService {
  /// A successful return proves the original operation cannot leave an owned connection open.
  public func closePendingConnection(_ operation: ServerSSHPendingConnection) async throws {
    let owner = try await identity()
    guard owner.serverID == operation.owner.serverID else { throw ServerServiceError.staleIdentity }
    func lookup() async throws -> ServerSSHConnectionSnapshot {
      struct Request: Encodable, Sendable { let operationID: String }
      let snapshot = try await client.execute(
        method: "ssh.connections.operation", payload: Request(operationID: operation.operationID),
        identity: owner, returning: ServerSSHConnectionSnapshot.self
      ).value
      guard snapshot.resource.owner == operation.owner,
        snapshot.resource.operationID == operation.operationID
      else { throw ServerServiceError.staleIdentity }
      return snapshot
    }
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while true {
      do {
        let connection = try await lookup()
        try await closeConnectionForRemoval(connection.resource)
        if owner == operation.owner { try await releaseConnectionReceipt(operation) }
        return
      } catch ServerServiceError.remote(let code, _) where code == "missing_connection" {
        // An operation may still be staging or running. Only a terminal receipt
        // or an absent receipt plus absent durable association proves no work remains.
      }
      let exchange = SSHProfileExchange(client: client, identity: owner)
      let receipt: ServerSSHProfileOperationReceipt
      do {
        receipt = try await exchange.receipt(id: operation.operationID)
      } catch ServerServiceError.remote(let code, _) where code == "missing_operation" {
        do {
          let connection = try await lookup()
          try await closeConnectionForRemoval(connection.resource)
        } catch ServerServiceError.remote(let code, _) where code == "missing_connection" {
          return
        }
        return
      }
      // Receipts belong to one run. Never release a replacement run's receipt.
      guard owner == operation.owner else { throw ServerServiceError.staleIdentity }
      if receipt.state == "staging" || receipt.state == "completed" && receipt.error != nil {
        struct Request: Encodable, Sendable { let id: String }
        let released = try await client.execute(
          method: "ssh.exchange.release", payload: Request(id: operation.operationID),
          identity: operation.owner, returning: ServerSSHProfileOperationReceipt.self
        ).value
        guard released.id == operation.operationID, released.state != "running" else {
          throw ServerServiceError.invalidResponse
        }
        return
      }
      guard ContinuousClock.now < deadline else {
        throw ServerSSHExchangeError.unconfirmed(operationID: operation.operationID)
      }
      try await Task.sleep(for: .milliseconds(100))
    }
  }
}
