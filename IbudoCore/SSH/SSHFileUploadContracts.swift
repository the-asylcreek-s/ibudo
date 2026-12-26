import Foundation

public enum SSHFileUploadCollisionPolicy: String, Codable, Sendable, CaseIterable {
  case keepBoth, replace, skip
}

public enum SSHFileUploadError: Error, Sendable, Equatable {
  case sourceUnavailable, sourceNotRegular, sourceChanged
  case invalidDestination, staleDestination, helperUnavailable, staleSession
  case connectionEnded, reconnectFailed
  case sameFile, destinationUnavailable, writeFailed, checksumMismatch
  case protocolFailure, idleTimeout, cancelled, unconfirmed
  case folderExists, nameTaken, permissionDenied
  /// An earlier file stopped the batch before this one began.
  case notStarted
  case remote(String)
}

public struct SSHFileUploadResult: Sendable, Equatable {
  public enum Outcome: String, Codable, Sendable { case uploaded, skipped }
  public let outcome: Outcome
  public let basename: String
  public let path: String
  public let bytes: Int64

  public init(outcome: Outcome, basename: String, path: String, bytes: Int64) {
    self.outcome = outcome
    self.basename = basename
    self.path = path
    self.bytes = bytes
  }
}
