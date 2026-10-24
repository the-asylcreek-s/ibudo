import Foundation
import IbudoCore
import Network

public struct GitHubLocalHTTPExecutor: GitHubHTTPExecuting {
  private let environmentResolver: any RepositoryEnvironmentResolving
  private let sessionConfiguration: @Sendable () -> URLSessionConfiguration
  private let credentialResolver: any GitHubCredentialResolving

  public init(
    environmentResolver: any RepositoryEnvironmentResolving = RepositoryEnvironmentResolver(),
    credentialResolver: any GitHubCredentialResolving = GitHubCredentialResolver(),
    sessionConfiguration: @escaping @Sendable () -> URLSessionConfiguration = { .ephemeral }
  ) {
    self.sessionConfiguration = sessionConfiguration
    self.environmentResolver = environmentResolver
    self.credentialResolver = credentialResolver
  }

  public func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    let deadline = Date().addingTimeInterval(request.timeout)
    let first = await executeOnce(request)
    guard request.semantics == .read, let delay = retryDelay(first),
      delay < deadline.timeIntervalSinceNow
    else { return first }
    do { try await Task.sleep(for: .seconds(delay)) } catch {
      return .init(outcome: .notDispatched, failure: .cancelled)
    }
    let remaining = deadline.timeIntervalSinceNow
    guard remaining > 0 else { return first }
    return await executeOnce(
      GitHubHTTPRequest(
        host: request.host, path: request.path,
        method: request.method, semantics: request.semantics, body: request.body,
        timeout: remaining, responseLimit: request.responseLimit,
        correlationID: request.correlationID, avatarURL: request.avatarURL))
  }

  private func retryDelay(_ result: GitHubHTTPResult) -> TimeInterval? {
    let rateLimited =
      result.statusCode == 429
      || (result.statusCode == 403 && result.headers["x-ratelimit-remaining"] == "0")
    guard
      result.failure == .transport || rateLimited
        || [502, 503, 504].contains(result.statusCode ?? 0)
    else { return nil }
    if let retry = result.headers["retry-after"] {
      if let seconds = TimeInterval(retry), seconds >= 0 { return seconds }
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(secondsFromGMT: 0)
      formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
      guard let date = formatter.date(from: retry) else { return nil }
      return max(0, date.timeIntervalSinceNow)
    }
    if rateLimited, let reset = result.headers["x-ratelimit-reset"].flatMap(TimeInterval.init) {
      return max(0, Date(timeIntervalSince1970: reset).timeIntervalSinceNow)
    }
    return rateLimited ? nil : 1
  }

  private func executeOnce(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    let started = Date()
    let url: URL
    let token: String?
    let proxy: GitHubProxyConfiguration?
    do {
      url = try request.destination()
      guard let scope = GitHubEnvironmentScope.current, scope.root.hasPrefix("/"), scope.root != "/"
      else { throw GitHubHTTPFailure.environmentUnavailable }
      let environment = try await scope.environment(using: environmentResolver)
      proxy = try GitHubProxyConfiguration.resolve(environment: environment, destination: url)
      token =
        request.avatarURL == nil
        ? try await scope.token(
          host: request.host, environment: environment, using: credentialResolver)
        : nil
      guard token?.contains("\r") != true, token?.contains("\n") != true else {
        throw GitHubHTTPFailure.authenticationRequired
      }
      try Task.checkCancellation()
    } catch {
      return .init(outcome: .notDispatched, failure: Self.failure(error))
    }
    let remaining = request.timeout - Date().timeIntervalSince(started)
    guard remaining > 0 else { return .init(outcome: .notDispatched, failure: .timeout) }
    let configuration = sessionConfiguration()
    // gh uses repository proxy variables, not implicit macOS system proxy settings.
    // An empty legacy dictionary overrides Network proxy configurations, so never combine them.
    if proxy == nil && configuration.proxyConfigurations.isEmpty
      && configuration.connectionProxyDictionary == nil
    {
      configuration.connectionProxyDictionary = [:]
    }
    if let proxy { configuration.proxyConfigurations = [proxy.networkConfiguration()] }
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.urlCache = nil
    configuration.urlCredentialStorage = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.timeoutIntervalForRequest = remaining
    configuration.timeoutIntervalForResource = remaining
    let delegate = GitHubHTTPRedirectDelegate()
    let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var wire = URLRequest(url: url, timeoutInterval: remaining)
    wire.httpMethod = request.method.rawValue
    wire.httpBody = request.body
    if let token { wire.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    wire.setValue(
      request.avatarURL == nil ? "application/vnd.github+json" : "image/*",
      forHTTPHeaderField: "Accept")
    wire.setValue("application/json", forHTTPHeaderField: "Content-Type")
    wire.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
    wire.setValue("Ibudo", forHTTPHeaderField: "User-Agent")
    do {
      let (bytes, response) = try await session.bytes(for: wire)
      guard let response = response as? HTTPURLResponse else {
        return .init(outcome: .uncertain, failure: .transport)
      }
      var headers: [String: String] = [:]
      for name in [
        "link", "retry-after", "x-ratelimit-limit", "x-ratelimit-remaining", "x-ratelimit-reset",
        "x-github-request-id",
      ] {
        if let value = response.value(forHTTPHeaderField: name) { headers[name] = value }
      }
      if (300..<400).contains(response.statusCode) {
        return .init(statusCode: response.statusCode, headers: headers, failure: .redirectRefused)
      }
      var body = Data()
      for try await byte in bytes {
        guard body.count < request.responseLimit else {
          return .init(
            statusCode: response.statusCode, headers: headers,
            outcome: .uncertain, failure: .responseTooLarge)
        }
        body.append(byte)
      }
      return .init(body: body, statusCode: response.statusCode, headers: headers)
    } catch {
      // Once handed to URLSession, even cancellation does not prove the server saw nothing.
      return .init(outcome: .uncertain, failure: Self.failure(error))
    }
  }

  private static func failure(_ error: Error) -> GitHubHTTPFailure {
    if let failure = error as? GitHubHTTPFailure { return failure }
    if error is CancellationError { return .cancelled }
    if let error = error as? URLError {
      if error.code == .cancelled { return .cancelled }
      if error.code == .timedOut { return .timeout }
      return .transport
    }
    return .environmentUnavailable
  }
}

private final class GitHubHTTPRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

extension GitHubHTTPResult {
  public func requireBody(host: String) throws -> Data {
    switch failure {
    case .credentialExecutableMissing: throw GitHubServiceError.executableMissing
    case .environmentUnavailable: throw GitHubServiceError.environmentUnavailable
    case .authenticationRequired:
      throw GitHubServiceError.authenticationRequired(candidateHost: host)
    case .cancelled: throw GitHubServiceError.cancelled
    case .timeout: throw GitHubServiceError.timeout
    case .responseTooLarge, .invalidRequest: throw GitHubServiceError.malformedOutput
    case .unsupportedNetworkConfiguration: throw GitHubServiceError.unsupportedNetworkConfiguration
    case .transport, .redirectRefused: throw GitHubServiceError.commandFailed
    case nil: break
    }
    if statusCode == 401 { throw GitHubServiceError.authenticationRequired(candidateHost: host) }
    guard succeeded else { throw GitHubServiceError.commandFailed }
    return body
  }
}
