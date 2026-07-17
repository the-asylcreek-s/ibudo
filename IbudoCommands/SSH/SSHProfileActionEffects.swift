import Foundation
import IbudoCore

public enum SSHProfileActionEffectResult: Sendable, Equatable {
  case succeeded
  case unavailable
  case failed
}

public struct SSHInvalidProfileDeletionIntent: Sendable, Equatable {
  public let profileID: UUID
  public let token: SSHInvalidProfileDeletionToken

  public init(profileID: UUID, token: SSHInvalidProfileDeletionToken) {
    self.profileID = profileID
    self.token = token
  }
}
