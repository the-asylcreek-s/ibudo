import Foundation
import IbudoCore
import Testing

struct RelayTargetSwiftPMTests {
  @Test(arguments: [
    ("http://localhost:3000", "localhost", UInt16(3000)),
    ("https://127.0.0.1:8443/x", "localhost", 8443),
    ("http://[::1]:5173", "localhost", 5173),
    ("http://LOCALHOST", "localhost", 80),
    ("https://localhost", "localhost", 443),
    ("http://127.0.0.2:9000", "127.0.0.2", 9000),
  ])
  func acceptsLoopbackURLs(input: String, host: String, port: UInt16) throws {
    let url = try #require(URL(string: input))
    #expect(RelayTarget(url: url) == .loopback(host: host, port: port))
  }

  @Test(arguments: [
    "http://example.com:3000", "http://192.168.1.5:3000", "http://app.localhost:3000",
    "http://127.0.0.1.nip.io:80", "http://127.0.0:80", "http://0.0.0.0:80", "ftp://localhost",
    "http://localhost:0", "http://localhost:70000", "file:///tmp/x", "localhost:3000",
  ])
  func rejectsOtherURLs(input: String) {
    let url = URL(string: input)
    #expect(url.flatMap { RelayTarget(url: $0) } == nil)
  }

  @Test func portRewriteKeepsEverythingElse() throws {
    let url = try #require(URL(string: "https://127.0.0.1:8443/a/b?q=1&r=2#frag"))
    #expect(url.replacingPort(4001)?.absoluteString == "https://127.0.0.1:4001/a/b?q=1&r=2#frag")
    let ipv6 = try #require(URL(string: "http://[::1]/x"))
    #expect(ipv6.replacingPort(3000)?.absoluteString == "http://[::1]:3000/x")
  }
}
