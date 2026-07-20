import Foundation
import IbudoCore

public enum SSHSecretDeliveryResult: Sendable, Equatable {
  case delivered
  case unavailable
  case failedBeforeDelivery
  case failedMayBePartial
}

@MainActor
protocol SSHSecretDeliveringAdapter: AnyObject {
  func supportsSSHSecretDelivery(
    to paneContentID: PaneContentID,
    expectedGeneration: SSHProcessGeneration
  ) -> Bool

  func deliverSSHSecret(
    _ bytes: Data,
    to paneContentID: PaneContentID,
    expectedGeneration: SSHProcessGeneration
  ) -> SSHSecretDeliveryResult
}
