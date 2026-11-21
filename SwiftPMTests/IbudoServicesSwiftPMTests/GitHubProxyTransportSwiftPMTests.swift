import Foundation
import IbudoServices
import Testing

@Suite(.serialized)
struct GitHubProxyTransportSwiftPMTests {
  @Test(arguments: ["http", "socks5", "socks5h"])
  func repositoryProxyReceivesDestinationAndIsolatesCredentials(scheme: String) async throws {
    let server = try await GitHubProxyTestServer(mode: scheme == "http" ? "http" : "socks", authentication: true)
    let response = await request(proxy: "\(scheme)://proxy-user:proxy%3Apassword@127.0.0.1:\(server.port)")
    #expect(!response.succeeded)
    #expect(response.failure != .unsupportedNetworkConfiguration)
    #expect(server.observations["requests", default: 0] >= 1, "proxy observations: \(server.observations); failure: \(String(describing: response.failure))")
    #expect(server.observations["authenticated", default: 0] >= 1)
    #expect(server.observations["origin_credential_leaked", default: 0] == 0)
    #expect(server.observations["unexpected_destination", default: 0] == 0)
  }

  @Test func HTTPSProxyRejectsUntrustedCertificateBeforeCredentials() async throws {
    let server = try await GitHubProxyTestServer(mode: "tls", authentication: true)
    let result = await request(proxy: "https://proxy-user:proxy%3Apassword@127.0.0.1:\(server.port)")
    #expect(result.failure == .transport)
    #expect(await server.eventualObservation("tls_rejected") >= 1)
    #expect(server.observations["requests", default: 0] == 0)
    #expect(server.observations["authenticated", default: 0] == 0)
  }

  @Test func concurrentRootsDoNotShareProxyCredentials() async throws {
    let first = try await GitHubProxyTestServer(authentication: true)
    let second = try await GitHubProxyTestServer()
    async let one = request(proxy: "http://proxy-user:proxy%3Apassword@127.0.0.1:\(first.port)", root: "/first")
    async let two = request(proxy: "http://127.0.0.1:\(second.port)", root: "/second")
    _ = await (one, two)
    #expect(first.observations["authenticated", default: 0] >= 1)
    #expect(second.observations["requests", default: 0] >= 1)
    #expect(second.observations["unexpected_proxy_credential", default: 0] == 0)
  }

  // These read-only acceptance checks tunnel TLS to GitHub with a synthetic invalid token.
  // A 401 proves the complete connection reached GitHub without requiring user credentials.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_GITHUB_PROXY_LIVE"] == "1"),
    arguments: ["http", "socks5", "socks5h"])
  func liveTunnelReachesGitHub(scheme: String) async throws {
    let server = try await GitHubProxyTestServer(mode: scheme == "http" ? "http" : "socks", forwarding: true, authentication: true)
    let result = await request(proxy: "\(scheme)://proxy-user:proxy%3Apassword@127.0.0.1:\(server.port)")
    #expect(result.statusCode == 401)
    #expect(result.failure == nil)
    #expect(server.observations["tunnels", default: 0] >= 1)
    #expect(server.observations["origin_credential_leaked", default: 0] == 0)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_GITHUB_PROXY_LIVE"] == "1"))
  func liveBypassAndProxyFailureNeverFallBack() async throws {
    let proxy = try await GitHubProxyTestServer()
    let address = "http://127.0.0.1:\(proxy.port)"
    let bypass = await request(proxy: address, bypass: "api.github.com:443")
    #expect(bypass.statusCode == 401)
    #expect(proxy.observations["connections", default: 0] == 0)
    let denied = await request(proxy: address)
    #expect(denied.failure == .transport)
    #expect(denied.statusCode == nil)
    #expect(proxy.observations["requests", default: 0] >= 1)
  }

  private func request(proxy: String, bypass: String = "", root: String = "/fixture") async -> GitHubHTTPResult {
    let executor = GitHubLocalHTTPExecutor(environmentResolver: GitHubTestEnvironment(values: [
      "GH_TOKEN": "synthetic-invalid-proxy-test-token", "HTTPS_PROXY": proxy, "NO_PROXY": bypass,
    ]))
    return await GitHubEnvironmentScope.withRoot(root) {
      await executor.execute(.init(host: "github.com", path: "user", semantics: .mutation, timeout: 10))
    }
  }
}
