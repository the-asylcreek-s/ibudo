import Foundation

public enum GitHubRemoteMethod: String, Codable, Sendable {
  case begin = "github.begin"
  case http = "github.http"
  case avatar = "github.avatar"
  case end = "github.end"
  case inspect = "github.inspect"
}

/// Credentials and environment values never form part of this wire contract.
public struct GitHubRemoteRequest: Codable, Sendable {
  public let method: GitHubRemoteMethod
  public var repository: String?
  public var root: String?
  public var context: String?
  public var correlationID: String?
  public var timeoutMS: Int?
  public var host: String?
  public var path: String?
  public var httpMethod: String?
  public var semantics: String?
  public var inputBytes: Int?
  public var responseLimit: Int?
  public var resolveSSH: Bool?
  public var sshUser: String?
  public var sshPort: Int?
  public init(method: GitHubRemoteMethod) { self.method = method }
}

public struct GitHubRemoteResult: Codable, Sendable {
  public var context: String?
  public var statusCode: Int?
  public var headers: [String: String]?
  public var outcome: String?
  public var failure: String?
  public var hostname: String?
  public var hasStoredLogin: Bool?
  public var configuredHost: String?
  public init() {}
}

public struct GitHubRemoteResponse: Sendable {
  public let result: GitHubRemoteResult
  public let body: Data
  public init(result: GitHubRemoteResult, body: Data = Data()) {
    self.result = result
    self.body = body
  }
}

public protocol GitHubRemoteTransporting: Sendable {
  func supportsGitHub(receipt: GitRemoteExecutionReceipt) async -> Bool
  func performGitHub(
    _ request: GitHubRemoteRequest, receipt: GitRemoteExecutionReceipt,
    input: Data
  ) async throws -> GitHubRemoteResponse
}
