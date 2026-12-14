import Foundation
import IbudoCore

internal struct RemoteToolDiagnosticLifecycle {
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
