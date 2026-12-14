import Foundation
import IbudoCore

public enum SSHSecretDeliveryResult: Sendable, Equatable {
  case delivered
  case unavailable
  case failedBeforeDelivery
  case failedMayBePartial
}
