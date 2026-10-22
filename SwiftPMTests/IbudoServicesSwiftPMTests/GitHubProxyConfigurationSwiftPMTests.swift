import Foundation
@testable import IbudoServices
import Testing

struct GitHubProxyConfigurationSwiftPMTests {
  @Test func proxySchemesCredentialsAndEnvironmentPrecedence() throws {
    let destination = try GitHubHTTPRequest(host: "github.com", path: "user").destination()
    for (value, scheme, port) in [
      ("proxy.example:8080", "http", 8080), ("http://proxy.example", "http", 80),
      ("https://proxy.example", "https", 443), ("socks5://proxy.example", "socks5", 1080),
      ("socks5h://proxy.example", "socks5h", 1080),
    ] {
      let proxy = try #require(try GitHubProxyConfiguration.resolve(
        environment: ["https_proxy": value], destination: destination))
      #expect(proxy.scheme == scheme)
      #expect(proxy.port == port)
      #expect(!proxy.networkConfiguration().allowFailover)
    }
    let proxy = try #require(try GitHubProxyConfiguration.resolve(environment: [
      "HTTPS_PROXY": "https://user%40name:p%3Ass@proxy.example:8443", "https_proxy": "http://other:8080",
    ], destination: destination))
    #expect(proxy.host == "proxy.example")
    #expect(proxy.username == "user@name")
    #expect(proxy.password == "p:ss")
    #expect(try GitHubProxyConfiguration.resolve(environment: ["HTTP_PROXY": "http://other", "ALL_PROXY": "http://other"],
      destination: destination) == nil)
  }

  @Test func bypassUsesMappedAPIHostAndRepositorySnapshot() throws {
    let destination = try GitHubHTTPRequest(host: "github.com", path: "user").destination()
    for rule in ["api.github.com", "github.com", ".github.com", "*.github.com", "api.github.com:443", "*"] {
      #expect(try GitHubProxyConfiguration.resolve(environment: ["HTTPS_PROXY": "http://proxy:8080", "NO_PROXY": rule],
        destination: destination) == nil)
    }
    for rule in ["api.github.com:80", "evilgithub.com", "github.com.evil", ".api.github.com"] {
      #expect(try GitHubProxyConfiguration.resolve(environment: ["HTTPS_PROXY": "http://proxy:8080", "NO_PROXY": rule],
        destination: destination) != nil)
    }
    let environment = ["HTTPS_PROXY": "http://proxy:8080", "NO_PROXY": "other.test", "no_proxy": "*"]
    #expect(try GitHubProxyConfiguration.resolve(environment: environment, destination: destination) != nil)
    #expect(try GitHubProxyConfiguration.resolve(environment: ["HTTPS_PROXY": "http://first:8080"], destination: destination)?.host == "first")
    #expect(try GitHubProxyConfiguration.resolve(environment: ["HTTPS_PROXY": "http://second:8080"], destination: destination)?.host == "second")
  }

  @Test func bypassIPRangesPortsAndDomainBoundaries() {
    for (host, rule, expected) in [
      ("10.1.2.3", "10.0.0.0/8", true), ("11.1.2.3", "10.0.0.0/8", false),
      ("10.1.2.3", "10.1.2.3:443", true), ("10.1.2.3", "10.1.2.3:80", false),
      ("2001:db8::1", "2001:db8::/32", true), ("2001:db9::1", "2001:db8::/32", false),
      ("2001:db8::1", "[2001:db8::1]:443", true), ("2001:db8::1", "[2001:db8::1]:80", false),
      ("localhost", "", true), ("127.0.0.2", "", true), ("::1", "", true),
      ("::ffff:127.0.0.1", "", true), ("repo.example", "EXAMPLE", true),
      ("repo.example", " example , other.test ", true), ("badexample", "example", false),
      ("example", ".example", false), ("sub.example", ".example", true),
      ("example", "*.example", false), ("example", "*example", false),
      ("api.example", "10.0.0.0/8", false), ("10.1.1.1", "10.0.0.0/99", false),
    ] {
      #expect(GitHubProxyConfiguration.bypasses(host: host, port: 443, rules: rule) == expected)
    }
  }

  @Test func malformedActiveProxyNeverFallsBack() throws {
    let destination = try GitHubHTTPRequest(host: "github.com", path: "user").destination()
    for value in ["http://", "http://proxy:0", "http://proxy:65536", "http://proxy:bad", "ftp://proxy",
      "http://proxy/path", "http://proxy?token=private", "http://proxy#fragment", "http://bad host:80"] {
      #expect(throws: GitHubHTTPFailure.unsupportedNetworkConfiguration) {
        try GitHubProxyConfiguration.resolve(environment: ["HTTPS_PROXY": value], destination: destination)
      }
    }
    #expect(try GitHubProxyConfiguration.resolve(environment: ["HTTPS_PROXY": "bad://proxy", "NO_PROXY": "*"],
      destination: destination) == nil)
  }
}
