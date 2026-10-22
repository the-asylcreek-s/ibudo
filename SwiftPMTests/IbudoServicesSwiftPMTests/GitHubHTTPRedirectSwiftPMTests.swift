import Foundation
import IbudoServices
import Testing

@Suite("GitHubHTTPRedirectSwiftPMTests", .serialized)
struct GitHubHTTPRedirectSwiftPMTests {
  @Test func foundationFollowsRedirectButGitHubExecutorRefusesIt() async throws {
    RedirectFixtureProtocol.state.reset()
    let baseline = URLSession(configuration: Self.configuration())
    defer { baseline.invalidateAndCancel() }
    let (_, baselineResponse) = try await baseline.data(
      from: URL(string: "https://api.github.com/user")!)
    #expect((baselineResponse as? HTTPURLResponse)?.statusCode == 200)
    #expect(RedirectFixtureProtocol.state.targetLoads == 1)

    RedirectFixtureProtocol.state.reset()
    let executor = GitHubLocalHTTPExecutor(
      environmentResolver: GitHubTestEnvironment(values: ["GH_TOKEN": "synthetic-redirect-token"]),
      sessionConfiguration: Self.configuration)
    let result = await GitHubEnvironmentScope.withRoot("/fixture") {
      await executor.execute(.init(host: "github.com", path: "user", timeout: 3))
    }
    #expect(result.statusCode == 302)
    #expect(result.failure == .redirectRefused)
    #expect(RedirectFixtureProtocol.state.sourceLoads == 1)
    #expect(RedirectFixtureProtocol.state.targetLoads == 0)
  }

  private static func configuration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [RedirectFixtureProtocol.self]
    return configuration
  }
}

private final class RedirectFixtureState: @unchecked Sendable {
  private let lock = NSLock()
  private var source = 0
  private var target = 0
  var sourceLoads: Int { lock.withLock { source } }
  var targetLoads: Int { lock.withLock { target } }
  func reset() { lock.withLock { source = 0; target = 0 } }
  func record(isTarget: Bool) {
    lock.withLock {
      if isTarget { target += 1 } else { source += 1 }
    }
  }
}

private final class RedirectFixtureProtocol: URLProtocol, @unchecked Sendable {
  static let state = RedirectFixtureState()
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let target = request.url?.host == "redirect-target.invalid"
    Self.state.record(isTarget: target)
    if target {
      let response = HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
      return
    }
    let destination = URL(string: "https://redirect-target.invalid/collect")!
    let response = HTTPURLResponse(
      url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
      headerFields: ["Location": destination.absoluteString])!
    client?.urlProtocol(
      self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
