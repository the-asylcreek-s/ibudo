import Foundation

public struct ServerSSHTransferSession: Codable, Sendable, Equatable {
  public let connectionID: String
  public let generation: String
  public let sessionID: String
  public init(resource: ServerSSHConnectionResource, sessionID: String) {
    connectionID = resource.connectionID
    generation = resource.generation
    self.sessionID = sessionID
  }
}

/// Bounded owner upload commands. Optional fields are omitted from unrelated operations.
public struct ServerSSHUploadRequest: Codable, Sendable {
  /// The owner's `ssh.upload.append` limit. Each chunk is one request, so through a forwarded
  /// server small chunks are bound by the per-request round trip rather than the network.
  public static let maximumChunkBytes = 1 << 20

  public var connectionID: String
  public var generation: String
  public var sessionID: String
  public var id: String?
  public var destination: String?
  public var basename: String?
  public var expectedSize: Int64?
  public var collisionPolicy: SSHFileUploadCollisionPolicy?
  public var offset: Int64?
  public var data: Data?
  public var sha256: String?
  /// Owners without `files.mkdir` reject these two, so they are set only to `true`.
  public var executable: Bool?
  public var quiet: Bool?

  public init(resource: ServerSSHConnectionResource, sessionID: String) {
    connectionID = resource.connectionID
    generation = resource.generation
    self.sessionID = sessionID
  }
}

public struct ServerSSHCopyRequest: Codable, Sendable {
  public let source: ServerSSHTransferSession
  public let destination: ServerSSHTransferSession
  public let path: String
  public let revision: String
  public let size: Int64
  public let directory: String
  public let collisionPolicy: SSHFileUploadCollisionPolicy
  public let quiet: Bool?

  public init(
    source: ServerSSHTransferSession, destination: ServerSSHTransferSession,
    path: String, revision: String, size: Int64, directory: String,
    collisionPolicy: SSHFileUploadCollisionPolicy, quiet: Bool = false
  ) {
    self.source = source
    self.destination = destination
    self.path = path
    self.revision = revision
    self.size = size
    self.directory = directory
    self.collisionPolicy = collisionPolicy
    self.quiet = quiet ? true : nil
  }
}

public struct ServerSSHUploadStatus: Codable, Sendable {
  public let id: String
  public let state: String
  public let received: Int64
  public let expectedSize: Int64
  public let result: Result?
  public let error: String?

  public struct Result: Codable, Sendable {
    public let type: String
    public let operationID: String?
    public let outcome: SSHFileUploadResult.Outcome?
    public let basename: String?
    public let path: String?
    public let bytes: Int64
  }
}

public struct ServerSSHPasteDirectory: Codable, Sendable {
  public let id: String
  public let directory: String?
}
