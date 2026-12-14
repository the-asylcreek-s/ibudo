import Foundation
import Testing

@testable import IbudoServices

@Suite("GitHubHTTPSessionPoolSwiftPMTests", .serialized)
struct GitHubHTTPSessionPoolSwiftPMTests {
  @Test func scopeSharesOneSessionAndInvalidatesItWhenItEnds() async throws {
    let counter = SessionCounter()
    PoolFixtureProtocol.state.configure(body: Data("{}".utf8))
    let executor = executor(counter)
    var captured: GitHubEnvironmentScope.Snapshot?
    await GitHubEnvironmentScope.withRoot("/repo") {
      captured = GitHubEnvironmentScope.current
      for _ in 0..<3 {
        #expect(await executor.execute(.init(host: "github.com", path: "user")).succeeded)
      }
      #expect(counter.value == 1)
      #expect(GitHubEnvironmentScope.current?.httpSessions.sessionCount == 1)
    }
    let scope = try #require(captured)
    #expect(scope.httpSessions.sessionCount == 0)
    // A request that outlives its scope still works, on a session nobody pools.
    let late = scope.httpSessions.session(for: nil) {
      GitHubPooledHTTPSession(configuration: .ephemeral)
    }
    #expect(late.pooled == false)
    late.session.invalidate()

    await GitHubEnvironmentScope.withRoot("/repo") {
      #expect(await executor.execute(.init(host: "github.com", path: "user")).succeeded)
    }
    #expect(counter.value == 2)
  }

  @Test func poolKeepsOneSessionPerProxy() throws {
    let url = try #require(URL(string: "https://api.github.com/user"))
    let proxy = try GitHubProxyConfiguration.resolve(
      environment: ["HTTPS_PROXY": "http://proxy.test:8080"], destination: url)
    let other = try GitHubProxyConfiguration.resolve(
      environment: ["HTTPS_PROXY": "http://other.test:8080"], destination: url)
    let pool = GitHubHTTPSessionPool()
    var made = 0
    func session(_ proxy: GitHubProxyConfiguration?) -> GitHubPooledHTTPSession {
      pool.session(for: proxy) {
        made += 1
        return GitHubPooledHTTPSession(configuration: .ephemeral)
      }.session
    }
    let first = session(proxy)
    #expect(session(proxy) === first)
    #expect(session(other) !== first)
    #expect(session(nil) !== first)
    #expect(made == 3)
    #expect(pool.sessionCount == 3)
    pool.close()
    #expect(pool.sessionCount == 0)
  }

  @Test func chunkedBodiesAreBoundedExactlyAtTheLimit() async {
    PoolFixtureProtocol.state.configure(body: Data(repeating: 65, count: 1_000), chunk: 64)
    let executor = executor(SessionCounter())
    await GitHubEnvironmentScope.withRoot("/repo") {
      let exact = await executor.execute(
        .init(host: "github.com", path: "user", responseLimit: 1_000))
      #expect(exact.succeeded)
      #expect(exact.body.count == 1_000)

      let over = await executor.execute(
        .init(host: "github.com", path: "user", responseLimit: 999))
      #expect(over.failure == .responseTooLarge)
      #expect(over.outcome == .uncertain)
      #expect(over.statusCode == 200)
      #expect(over.body.isEmpty)
      // The session stays usable after a refused body.
      #expect(
        await executor.execute(.init(host: "github.com", path: "user", responseLimit: 1_000))
          .succeeded)
    }
  }

  @Test func cancellationStopsARequestWithoutPoisoningTheSession() async {
    PoolFixtureProtocol.state.configure(body: Data("{}".utf8), stall: true)
    let executor = executor(SessionCounter())
    await GitHubEnvironmentScope.withRoot("/repo") {
      let stalled = Task {
        await executor.execute(.init(host: "github.com", path: "user", timeout: 30))
      }
      await PoolFixtureProtocol.state.waitUntilStalled()
      stalled.cancel()
      #expect(await stalled.value.failure == .cancelled)

      PoolFixtureProtocol.state.configure(body: Data("{}".utf8))
      #expect(await executor.execute(.init(host: "github.com", path: "user")).succeeded)
    }
  }

  @Test func deadlineBoundsTheWholeTransfer() async {
    PoolFixtureProtocol.state.configure(body: Data("{}".utf8), stall: true)
    let executor = executor(SessionCounter())
    await GitHubEnvironmentScope.withRoot("/repo") {
      let result = await executor.execute(.init(host: "github.com", path: "user", timeout: 0.3))
      #expect(result.failure == .timeout)
    }
  }

  private func executor(
    _ counter: SessionCounter, environment: [String: String] = ["GH_TOKEN": "fixture-token"]
  ) -> GitHubLocalHTTPExecutor {
    GitHubLocalHTTPExecutor(
      environmentResolver: GitHubTestEnvironment(values: environment),
      sessionConfiguration: {
        counter.increment()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PoolFixtureProtocol.self]
        return configuration
      })
  }
}

private final class SessionCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var value: Int { lock.withLock { count } }
  func increment() { lock.withLock { count += 1 } }
}

private final class PoolFixtureState: @unchecked Sendable {
  private let lock = NSLock()
  private var body = Data()
  private var chunk = Int.max
  private var stall = false
  private var stalled = false

  func configure(body: Data, chunk: Int = .max, stall: Bool = false) {
    lock.withLock {
      self.body = body
      self.chunk = chunk
      self.stall = stall
      stalled = false
    }
  }

  func plan() -> (Data, Int, Bool) { lock.withLock { (body, chunk, stall) } }
  func markStalled() { lock.withLock { stalled = true } }

  func waitUntilStalled() async {
    while !lock.withLock({ stalled }) { try? await Task.sleep(for: .milliseconds(2)) }
  }
}

private final class PoolFixtureProtocol: URLProtocol, @unchecked Sendable {
  static let state = PoolFixtureState()
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let (body, chunk, stall) = Self.state.plan()
    let response = HTTPURLResponse(
      url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if stall {
      Self.state.markStalled()
      return
    }
    var offset = 0
    while offset < body.count {
      let end = chunk == .max ? body.count : min(offset + chunk, body.count)
      client?.urlProtocol(self, didLoad: body[offset..<end])
      offset = end
    }
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
