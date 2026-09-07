import Foundation
import IbudoCore

internal struct RemoteToolDiagnosticLifecycle {
  private var lastEmission: [String: Date] = [:]

  mutating func snapshotEvents(
    previous: RemoteToolProviderSnapshot?, current: RemoteToolProviderSnapshot, now: Date
  ) -> [RemoteToolBridgeDiagnosticEvent] {
    var events: [RemoteToolBridgeDiagnosticEvent] = []
    for kind in [RemoteToolKind.tmux, .nvim] {
      let old = previous?.registrations.filter { $0.address.toolKind == kind } ?? []
      let new = current.registrations.filter { $0.address.toolKind == kind }
      let added = new.filter { candidate in !old.contains { $0.address == candidate.address } }
        .count
      let removed = old.filter { candidate in !new.contains { $0.address == candidate.address } }
        .count
      let updated = new.filter { candidate in
        old.contains { $0.address == candidate.address && $0 != candidate }
      }.count
      for (operation, count) in [
        (RemoteToolBridgeDiagnosticOperation.registrationAdded, added),
        (.registrationRemoved, removed), (.contextUpdated, updated),
      ] where count > 0 {
        events.append(
          RemoteToolBridgeDiagnosticEvent(
            operation: operation, result: .accepted,
            reason: .snapshotAccepted, toolKind: kind, count: count))
      }
      if added == 0, removed == 0, updated == 0, !new.isEmpty {
        events.append(
          RemoteToolBridgeDiagnosticEvent(
            operation: .snapshotRefreshed, result: .accepted,
            reason: .snapshotAccepted, toolKind: kind, count: new.count))
      }
    }
    return events.filter { admit($0, now: now) }
  }

  mutating func admit(_ event: RemoteToolBridgeDiagnosticEvent, now: Date) -> Bool {
    let interval: TimeInterval
    switch event.operation {
    case .snapshotRefreshed: interval = 30
    case .registrationAdded, .registrationRemoved, .contextUpdated, .snapshotRejected, .invalidate:
      interval = 1
    default: return true
    }
    let key = [
      event.operation.rawValue, event.toolKind?.rawValue ?? "none",
      event.result.rawValue, event.reason?.rawValue ?? "none",
    ].joined(separator: ":")
    if let last = lastEmission[key], now.timeIntervalSince(last) < interval { return false }
    lastEmission[key] = now
    return true
  }

  static func reason(for error: Error) -> RemoteToolBridgeDiagnosticReason {
    if let bridge = error as? RemoteToolBridgeError {
      switch bridge {
      case .invalidSnapshot: return .malformedSnapshot
      case .staleRegistration: return .staleRegistration
      case .unsupportedAction: return .unsupportedAction
      case .rejected: return .actionRejected
      case .helperRejected(let code):
        return RemoteToolBridgeDiagnosticReason(rawValue: code.rawValue) ?? .actionRejected
      case .unavailable: return .unavailable
      }
    }
    if let validation = error as? RemoteCapabilityFrameValidationError, validation == .deadline {
      return .deadline
    }
    return .unavailable
  }
}
