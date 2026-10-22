import Foundation
import Network
import Security
import Testing
@testable import IbudoServices

struct GitHubHTTPSProxySwiftPMTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["IBUDO_GITHUB_PROXY_LIVE"] == "1"))
  func trustedTLSProxyTunnelsToGitHub() async throws {
    let server = try await GitHubProxyTestServer(mode: "tls", forwarding: true, authentication: true)
    let certificate = try Data(contentsOf: server.directory.appendingPathComponent("cert.der"))
    let proxy = try #require(try GitHubProxyConfiguration.resolve(environment: [
      "HTTPS_PROXY": "https://proxy-user:proxy%3Apassword@127.0.0.1:\(server.port)",
    ], destination: URL(string: "https://api.github.com/user")!))
    let executor = GitHubLocalHTTPExecutor(
      environmentResolver: GitHubTestEnvironment(values: ["GH_TOKEN": "synthetic-invalid-proxy-test-token"]),
      sessionConfiguration: {
        let configuration = URLSessionConfiguration.ephemeral
        let tls = NWProtocolTLS.Options()
        // Trust only this fixture's certificate, only on this connection. Hostname checks remain active.
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, peer, complete in
          guard let anchor = SecCertificateCreateWithData(nil, certificate as CFData) else {
            complete(false)
            return
          }
          let trust = sec_trust_copy_ref(peer).takeRetainedValue()
          SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
          SecTrustSetAnchorCertificatesOnly(trust, true)
          complete(SecTrustEvaluateWithError(trust, nil))
        }, DispatchQueue(label: "github-proxy-fixture-trust"))
        configuration.proxyConfigurations = [proxy.networkConfiguration(tlsOptions: tls)]
        return configuration
      })
    let result = await GitHubEnvironmentScope.withRoot("/tls-proxy-fixture") {
      await executor.execute(.init(host: "github.com", path: "user", semantics: .mutation, timeout: 15))
    }
    #expect(result.statusCode == 401)
    #expect(result.failure == nil)
    #expect(server.observations["tls_established", default: 0] >= 1)
    #expect(server.observations["authenticated", default: 0] >= 1)
    #expect(server.observations["tunnels", default: 0] >= 1)
    #expect(server.observations["origin_credential_leaked", default: 0] == 0)
  }
}
