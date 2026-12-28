import Foundation
import IbudoCore

public enum GitHubHTTPMethod: String, Sendable {
  case get = "GET"
  case post = "POST"
  case patch = "PATCH"
  case put = "PUT"
  case delete = "DELETE"
}
public enum GitHubHTTPSemantics: Sendable { case read, mutation }
public enum GitHubHTTPOutcome: String, Sendable, Equatable {
  case notDispatched, responseReceived, uncertain
}
public enum GitHubHTTPFailure: String, Error, Sendable, Equatable {
  case invalidRequest, environmentUnavailable, credentialExecutableMissing, authenticationRequired
  case unsupportedNetworkConfiguration, cancelled, timeout, responseTooLarge, transport,
    redirectRefused
}

public struct GitHubHTTPRequest: Sendable {
  public let host: String
  public let path: String
  public let method: GitHubHTTPMethod
  public let semantics: GitHubHTTPSemantics
  public let body: Data?
  public let timeout: TimeInterval
  public let responseLimit: Int
  public let correlationID: UUID
  public let avatarURL: URL?

  public init(
    host: String, path: String, method: GitHubHTTPMethod = .get,
    semantics: GitHubHTTPSemantics = .read, body: Data? = nil,
    timeout: TimeInterval = 15, responseLimit: Int = 1_048_576, correlationID: UUID = UUID(),
    avatarURL: URL? = nil
  ) {
    self.host = host.lowercased()
    self.path = path
    self.method = method
    self.semantics = semantics
    self.body = body
    self.timeout = timeout
    self.responseLimit = responseLimit
    self.avatarURL = avatarURL
    self.correlationID = correlationID
  }

  public func destination() throws -> URL {
    guard !host.isEmpty,
      host.utf8.allSatisfy({
        (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
      }), !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."),
      !path.hasPrefix("/"), !path.contains("\\"), !path.contains("#"),
      !path.contains("://"), timeout > 0, timeout <= 120,
      responseLimit > 0, responseLimit <= 8_388_608, (body?.count ?? 0) <= 1_048_576
    else { throw GitHubHTTPFailure.invalidRequest }
    if let avatarURL {
      guard method == .get, semantics == .read, body == nil,
        GitHubAvatarURL.isAllowed(avatarURL, host: host)
      else { throw GitHubHTTPFailure.invalidRequest }
      return avatarURL
    }
    let apiHost: String
    let prefix: String
    if host == "github.com" {
      apiHost = "api.github.com"
      prefix = ""
    } else if host.hasSuffix(".ghe.com") {
      apiHost = "api.\(host)"
      prefix = ""
    } else {
      apiHost = host
      prefix = path == "graphql" ? "api/" : "api/v3/"
    }
    guard let url = URL(string: "https://\(apiHost)/\(prefix)\(path)"),
      url.host == apiHost, url.user == nil, url.password == nil,
      !url.path.split(separator: "/").contains("..")
    else { throw GitHubHTTPFailure.invalidRequest }
    return url
  }
}

public struct GitHubHTTPResult: Sendable, Equatable {
  public let body: Data
  public let statusCode: Int?
  public let headers: [String: String]
  public let outcome: GitHubHTTPOutcome
  public let failure: GitHubHTTPFailure?

  public init(
    body: Data = Data(), statusCode: Int? = nil, headers: [String: String] = [:],
    outcome: GitHubHTTPOutcome = .responseReceived, failure: GitHubHTTPFailure? = nil
  ) {
    self.body = body
    self.statusCode = statusCode
    self.headers = headers
    self.outcome = outcome
    self.failure = failure
  }

  public var succeeded: Bool {
    failure == nil && outcome == .responseReceived
      && statusCode.map { (200..<300).contains($0) } == true
  }
  public var didDispatch: Bool { outcome != .notDispatched }

  /// GitHub said no, so nothing changed. Any other reply that is not a clear success leaves the
  /// outcome open. The server decides the same way in `mutate` and `Merge`.
  var isRefusal: Bool {
    struct Reply: Decodable {
      struct Payload: Decodable {}
      struct Problem: Decodable { let type: String? }
      let data: [String: Payload?]?
      let errors: [Problem]
    }
    guard outcome == .responseReceived, let statusCode else { return false }
    if [400, 401, 403, 404, 405, 409, 412, 413, 415, 422, 429].contains(statusCode) { return true }
    // GraphQL answers a refused merge with status 200.
    guard succeeded, let reply = try? JSONDecoder().decode(Reply.self, from: body),
      reply.data?.values.contains(where: { $0 != nil }) != true, !reply.errors.isEmpty
    else { return false }
    return reply.errors.allSatisfy {
      ["UNPROCESSABLE", "FORBIDDEN", "NOT_FOUND"].contains($0.type)
    }
  }

  /// GitHub's own reason for refusing. GraphQL refusals arrive with status 200 and an `errors` list.
  var refusal: String? {
    struct Reply: Decodable {
      struct Problem: Decodable { let message: String? }
      let message: String?
      let errors: [Problem]?
    }
    guard failure == nil, outcome == .responseReceived,
      let reply = try? JSONDecoder().decode(Reply.self, from: body)
    else { return nil }
    let problems = (reply.errors ?? []).compactMap(\.message)
    let reason = problems.isEmpty ? (succeeded ? nil : reply.message) : problems.joined(separator: " ")
    return reason.map { SensitiveDataRedaction().sanitizeActivityContext($0) }
  }
}

public protocol GitHubHTTPExecuting: Sendable {
  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult
}
