import Foundation
import IbudoServices
import Testing

@Suite("GitHubHTTPTransportSwiftPMTests", .serialized)
struct GitHubHTTPTransportSwiftPMTests {
  @Test func endpointMappingAndUnsafeDestinations() throws {
    #expect(
      try GitHubHTTPRequest(host: "github.com", path: "graphql").destination().absoluteString
        == "https://api.github.com/graphql")
    #expect(
      try GitHubHTTPRequest(host: "company.ghe.com", path: "user").destination().absoluteString
        == "https://api.company.ghe.com/user")
    #expect(
      try GitHubHTTPRequest(host: "git.example.test", path: "graphql").destination().absoluteString
        == "https://git.example.test/api/graphql")
    #expect(
      try GitHubHTTPRequest(host: "git.example.test", path: "user").destination().absoluteString
        == "https://git.example.test/api/v3/user")
    for path in ["//evil.test/", "https://evil.test", "../user", "%2e%2e/user", "user#fragment"] {
      #expect(throws: GitHubHTTPFailure.invalidRequest) {
        try GitHubHTTPRequest(host: "github.com", path: path).destination()
      }
    }
    #expect(throws: GitHubHTTPFailure.invalidRequest) {
      try GitHubHTTPRequest(host: "github.com@evil.test", path: "user").destination()
    }
  }

  @Test func authorizationAndResponseMetadataStayWithinRequest() async throws {
    HTTPFixtureProtocol.state.configure(
      status: 200, body: Data("{}".utf8),
      headers: ["X-GitHub-Request-Id": "fixture", "Set-Cookie": "private=1"])
    let executor = fixtureExecutor()
    let response = await GitHubEnvironmentScope.withRoot("/repo") {
      await executor.execute(
        .init(
          host: "github.com", path: "graphql", method: .post,
          semantics: .read, body: Data(#"{"query":"query{viewer{login}}"}"#.utf8)))
    }
    #expect(response.succeeded)
    #expect(response.headers == ["x-github-request-id": "fixture"])
    #expect(HTTPFixtureProtocol.state.requests.count == 1)
    #expect(
      HTTPFixtureProtocol.state.requests.first?.value(forHTTPHeaderField: "Authorization")
        == "Bearer fixture-token")
  }

  @Test func boundedResponsesAndAmbiguousTransportNeverReplayMutation() async {
    HTTPFixtureProtocol.state.configure(status: 200, body: Data(repeating: 65, count: 32))
    let large = await execute(
      .init(
        host: "github.com", path: "repos/a/b/pulls", method: .post,
        semantics: .mutation, body: Data("{}".utf8), responseLimit: 8))
    #expect(large.failure == .responseTooLarge)
    #expect(large.outcome == .uncertain)
    #expect(large.body.isEmpty)
    #expect(HTTPFixtureProtocol.state.requests.count == 1)
    HTTPFixtureProtocol.state.configure(error: URLError(.networkConnectionLost))
    let failed = await execute(
      .init(host: "github.com", path: "repos/a/b/pulls", method: .post, semantics: .mutation))
    #expect(failed.outcome == .uncertain)
    #expect(failed.failure == .transport)
    #expect(HTTPFixtureProtocol.state.requests.count == 1)
  }

  @Test func redirectsAndAuthenticationFailuresNeverReplay() async {
    for status in [302, 401] {
      HTTPFixtureProtocol.state.configure(
        status: status, headers: ["Location": "http://attacker.test/collect"])
      let result = await execute(.init(host: "github.com", path: "user"))
      #expect(result.statusCode == status)
      #expect(!result.succeeded)
      #expect(HTTPFixtureProtocol.state.requests.count == 1)
      if status == 302 { #expect(result.failure == .redirectRefused) }
    }
  }

  @Test func repositoryProxyDoesNotBlockHTTPDispatch() async {
    HTTPFixtureProtocol.state.configure()
    let executor = fixtureExecutor(environment: [
      "HTTPS_PROXY": "http://private-proxy:8080", "GH_TOKEN": "fixture",
    ])
    let result = await GitHubEnvironmentScope.withRoot("/repo") {
      await executor.execute(.init(host: "github.com", path: "user"))
    }
    #expect(result.succeeded)
    #expect(HTTPFixtureProtocol.state.requests.count == 1)
  }

  @Test func safeReadsRetryOnceAndRespectRateLimitDeadline() async {
    HTTPFixtureProtocol.state.configure(
      status: 503, headers: ["Retry-After": "0"], statuses: [503, 200])
    let read = await execute(
      .init(host: "github.com", path: "graphql", method: .post, semantics: .read))
    #expect(read.succeeded)
    #expect(HTTPFixtureProtocol.state.requests.count == 2)
    HTTPFixtureProtocol.state.configure(
      status: 503, headers: ["Retry-After": "0"], statuses: [503, 200])
    let mutation = await execute(
      .init(host: "github.com", path: "graphql", method: .post, semantics: .mutation))
    #expect(mutation.statusCode == 503)
    #expect(HTTPFixtureProtocol.state.requests.count == 1)
    HTTPFixtureProtocol.state.configure(status: 429, headers: ["Retry-After": "60"])
    let limited = await execute(.init(host: "github.com", path: "user", timeout: 1))
    #expect(limited.statusCode == 429)
    #expect(HTTPFixtureProtocol.state.requests.count == 1)
  }

  @Test func avatarRetryNeverAttachesAPICredentials() async {
    HTTPFixtureProtocol.state.configure(
      status: 503, headers: ["Retry-After": "0"], statuses: [503, 200])
    let url = URL(string: "https://avatars.githubusercontent.com/u/123?s=64")!
    let result = await execute(.init(host: "github.com", path: "avatar", avatarURL: url))
    #expect(result.succeeded)
    #expect(HTTPFixtureProtocol.state.requests.count == 2)
    #expect(
      HTTPFixtureProtocol.state.requests.allSatisfy {
        $0.url == url && $0.value(forHTTPHeaderField: "Authorization") == nil
      })
  }

  private func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    await GitHubEnvironmentScope.withRoot("/repo") { await fixtureExecutor().execute(request) }
  }
  private func fixtureExecutor(environment: [String: String] = ["GH_TOKEN": "fixture-token"])
    -> GitHubLocalHTTPExecutor
  {
    GitHubLocalHTTPExecutor(
      environmentResolver: GitHubTestEnvironment(values: environment),
      sessionConfiguration: {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HTTPFixtureProtocol.self]
        return configuration
      })
  }
}

private final class HTTPFixtureState: @unchecked Sendable {
  private let lock = NSLock()
  private var values: (Int, Data, [String: String], URLError?) = (200, Data(), [:], nil)
  private var statuses: [Int] = []
  private var captured: [URLRequest] = []
  var requests: [URLRequest] { lock.withLock { captured } }
  func configure(
    status: Int = 200, body: Data = Data(), headers: [String: String] = [:], error: URLError? = nil,
    statuses: [Int] = []
  ) {
    lock.withLock {
      values = (status, body, headers, error)
      captured = []
      self.statuses = statuses
    }
  }
  func receive(_ request: URLRequest) -> (Int, Data, [String: String], URLError?) {
    lock.withLock {
      captured.append(request)
      if !statuses.isEmpty { values.0 = statuses.removeFirst() }
      return values
    }
  }
}

private final class HTTPFixtureProtocol: URLProtocol, @unchecked Sendable {
  static let state = HTTPFixtureState()
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let (status, body, headers, error) = Self.state.receive(request)
    if let error {
      client?.urlProtocol(self, didFailWithError: error)
      return
    }
    let response = HTTPURLResponse(
      url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
