import Foundation

public enum GitRemoteMethod: String, Codable, Sendable {
  case discover = "git.discover"
  case run = "git.run"
  case read = "git.read"
  case stat = "git.stat"
  case markerStat = "git.markerStat"
  case conflictRead = "git.conflictRead"
  case replace = "git.replace"
  case conflictStage = "git.conflictStage"
}

public struct GitRemoteRepositoryBinding: Codable, Sendable, Equatable {
  public let root: String
  public let token: String

  public init(root: String, token: String) {
    self.root = root
    self.token = token
  }
}

public enum GitRemoteAdministrativeMarker: String, Codable, Sendable {
  case mergeHead = "MERGE_HEAD"
  case rebaseMerge = "rebase-merge"
  case rebaseApply = "rebase-apply"
  case sequencer
  case cherryPickHead = "CHERRY_PICK_HEAD"
  case revertHead = "REVERT_HEAD"
}

public struct GitRemoteRequest: Codable, Sendable {
  public let method: GitRemoteMethod
  public var correlationID: String?
  public var marker: GitRemoteAdministrativeMarker?
  public var cwd: String?
  public var repository: String?
  public var root: String?
  public var githubContext: String?
  public var githubFetchRepositories: [GitHubRepositoryID]?
  public var arguments: [String]?
  public var environment: [String: String]?
  public var inputBytes: Int?
  public var timeoutMS: Int?
  public var stdoutLimit: UInt64?
  public var stderrLimit: UInt64?
  public var path: String?
  public var offset: Int64?
  public var maxBytes: Int?

  public init(method: GitRemoteMethod) { self.method = method }
}

public struct GitRemoteEvent: Codable, Sendable {
  public let kind: String
  public let data: Data?

  public init(kind: String, data: Data? = nil) {
    self.kind = kind
    self.data = data
  }
}

public struct GitRemoteResult: Codable, Sendable, Equatable {
  public var repositories: [GitRemoteRepositoryBinding]?
  public let exitCode: Int32
  public let didStart: Bool
  public let timedOut: Bool
  public let cancelled: Bool
  public let stdoutTruncated: Bool
  public let stderrTruncated: Bool
  public let code: String?
  public var data: Data?
  public let size: Int64?
  public let kind: String?
  /// Modification time of a `git.stat` target in nanoseconds since the epoch.
  public let modTimeNS: Int64?
}

public struct GitRemoteResponse: Sendable {
  public let result: GitRemoteResult
  public let stdout: Data
  public let stderr: Data

  public init(result: GitRemoteResult, stdout: Data = Data(), stderr: Data = Data()) {
    self.result = result
    self.stdout = stdout
    self.stderr = stderr
  }
}

public enum GitRemoteTransportError: Error, Sendable, Equatable {
  case unavailable
  case missingGit
  case staleContext
  case invalidRepository
  case tooLarge
  case protocolFailure
  case interrupted(didStart: Bool, dispatched: Bool)
}

public enum GitRemoteLimits {
  public static let chunkBytes = 32 * 1024
  public static let maximumInputBytes = 64 * 1024 * 1024
}

public protocol GitRemoteTransporting: Sendable {
  func performGit(
    _ request: GitRemoteRequest,
    receipt: GitRemoteExecutionReceipt,
    input: Data,
    onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse
}
