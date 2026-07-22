import Darwin
import Foundation
import IbudoCore

struct SSHRemoteCapabilityAcceptedProcessIdentity: Sendable {
  let role: SSHCapabilityProcessRole
  let processID: pid_t
  let processGroupID: pid_t
}

final class SSHRemoteCapabilityProcessEvidence: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [SSHRemoteCapabilityAcceptedProcessIdentity] = []
  private var writes: [SSHCapabilityProcessRole: Data] = [:]
  private let writeGate = SSHRemoteCapabilityWriteGate()

  var identities: [SSHRemoteCapabilityAcceptedProcessIdentity] { lock.withLock { values } }

  func record(role: SSHCapabilityProcessRole, processID: pid_t, processGroupID: pid_t) {
    lock.withLock {
      values.append(
        SSHRemoteCapabilityAcceptedProcessIdentity(
          role: role,
          processID: processID,
          processGroupID: processGroupID
        ))
    }
  }

  func recordWrite(role: SSHCapabilityProcessRole, data: Data) {
    lock.withLock { if writes[role] == nil { writes[role] = data } }
  }

  func hello(for role: SSHCapabilityProcessRole) -> RemoteCapabilityClientHello? {
    lock.withLock {
      guard let data = writes[role] else { return nil }
      return try? JSONDecoder().decode(
        RemoteCapabilityClientHello.self,
        from: Data(data.prefix { $0 != 0x0A }))
    }
  }

  func blockWrites(for role: SSHCapabilityProcessRole) async {
    await writeGate.block(role)
  }

  func beforeWrite(role: SSHCapabilityProcessRole) async {
    await writeGate.waitIfBlocked(role)
  }

  func waitUntilWriteBlocked(
    for role: SSHCapabilityProcessRole,
    timeout: Duration = .seconds(5)
  ) async throws {
    do {
      try await writeGate.waitUntilBlocked(role, timeout: timeout)
    } catch {
      await writeGate.release(role)
      throw error
    }
  }

  func releaseWrites(for role: SSHCapabilityProcessRole) async {
    await writeGate.release(role)
  }

  func writeIsBlocked(for role: SSHCapabilityProcessRole) async -> Bool {
    await writeGate.isBlocked(role)
  }
}

private actor SSHRemoteCapabilityWriteGate {
  private var blockedRoles: Set<SSHCapabilityProcessRole> = []
  private var releaseWaiters: [SSHCapabilityProcessRole: [CheckedContinuation<Void, Never>]] = [:]

  func block(_ role: SSHCapabilityProcessRole) { blockedRoles.insert(role) }

  func isBlocked(_ role: SSHCapabilityProcessRole) -> Bool { blockedRoles.contains(role) }

  func waitIfBlocked(_ role: SSHCapabilityProcessRole) async {
    guard blockedRoles.contains(role) else { return }
    await withCheckedContinuation { releaseWaiters[role, default: []].append($0) }
  }

  func waitUntilBlocked(
    _ role: SSHCapabilityProcessRole,
    timeout: Duration
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while releaseWaiters[role]?.isEmpty != false {
      guard clock.now < deadline else {
        throw SSHRemoteCapabilityWriteGateError.timeout(role)
      }
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  func release(_ role: SSHCapabilityProcessRole) {
    blockedRoles.remove(role)
    releaseWaiters.removeValue(forKey: role)?.forEach { $0.resume() }
  }
}

private enum SSHRemoteCapabilityWriteGateError: Error {
  case timeout(SSHCapabilityProcessRole)
}
