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
    ("http://0.0.0.0:8000", "localhost", 8000),
    ("http://[::]:8000", "localhost", 8000),
  ])
  func acceptsLoopbackURLs(input: String, host: String, port: UInt16) throws {
    let url = try #require(URL(string: input))
    #expect(RelayTarget(url: url) == .loopback(host: host, port: port))
  }

  @Test(arguments: [
    "http://example.com:3000", "http://192.168.1.5:3000", "http://app.localhost:3000",
    "http://127.0.0.1.nip.io:80", "http://127.0.0:80", "ftp://localhost",
    "http://localhost:0", "http://localhost:70000", "file:///tmp/x", "localhost:3000",
    "http://127.0.0.2:9000", "http://127.0.0.1.evil.com", "http://localhost./",
    "http://localhost:3000@evil.com",
  ])
  func rejectsOtherURLs(input: String) {
    let url = URL(string: input)
    #expect(url.flatMap { RelayTarget(url: $0) } == nil)
  }

  @Test func loopbackSpellingsShareOneTarget() throws {
    let targets = try ["http://[::1]:5173", "http://127.0.0.1:5173", "http://localhost:5173"]
      .map { try #require(URL(string: $0)) }
      .map { RelayTarget(url: $0) }
    #expect(Set(targets).count == 1)
    #expect(targets.first == .loopback(host: "localhost", port: 5173))
  }

  @Test func relayedURLKeepsPathQueryAndFragment() throws {
    let ipv6 = try #require(URL(string: "http://[::1]:5173/a?b#c"))
    #expect(ipv6.relayed(toLocalPort: 6000)?.absoluteString == "http://localhost:6000/a?b#c")
    let ipv4 = try #require(URL(string: "http://127.0.0.1:5173"))
    #expect(ipv4.relayed(toLocalPort: 6000)?.absoluteString == "http://127.0.0.1:6000")
    let named = try #require(URL(string: "https://localhost:8443/a/b?q=1&r=2#frag"))
    #expect(
      named.relayed(toLocalPort: 4001)?.absoluteString == "https://localhost:4001/a/b?q=1&r=2#frag")
  }

  @Test(arguments: ["http://0.0.0.0:8000/a", "http://[::]:8000/a"])
  func wildcardHostsAreRelayedAsLocalhost(input: String) throws {
    let url = try #require(URL(string: input))
    #expect(url.relayed(toLocalPort: 6000)?.absoluteString == "http://localhost:6000/a")
  }

  @Test(arguments: [
    "http://localhost:3000", "https://127.0.0.2", "http://[::1]:1", "http://0.0.0.0:8000",
    "http://[::]:8000", "http://app.localhost:3000", "http://LOCALHOST./",
  ])
  func loopbackWebURLs(input: String) throws {
    #expect(BrowserURLPolicy.isLoopbackWebURL(try #require(URL(string: input))))
  }

  @Test(arguments: [
    "http://example.com", "http://192.168.1.5:3000", "http://localhost.evil.com",
    "http://mylocalhost:3000", "ftp://localhost",
  ])
  func otherURLsAreNotLoopbackWebURLs(input: String) throws {
    #expect(!BrowserURLPolicy.isLoopbackWebURL(try #require(URL(string: input))))
  }

  @Test func portRewriteKeepsEverythingElse() throws {
    let url = try #require(URL(string: "https://127.0.0.1:8443/a/b?q=1&r=2#frag"))
    #expect(url.replacingPort(4001)?.absoluteString == "https://127.0.0.1:4001/a/b?q=1&r=2#frag")
  }

  @Test func sshPaneIDProducesSSHTargetAndDistinctKeys() throws {
    let url = try #require(URL(string: "http://127.0.0.1:3000/app"))
    let sshA = RelayTarget(url: url, sshPaneID: "pane-a")
    let sshB = RelayTarget(url: url, sshPaneID: "pane-b")
    let local = RelayTarget(url: url)
    #expect(sshA == .ssh(paneID: "pane-a", host: "localhost", port: 3000))
    #expect(sshA?.port == 3000)
    #expect(Set([sshA, sshB, local]).count == 3)
    #expect(RelayTarget(url: url, sshPaneID: "") == nil)
    let nonLoopback = try #require(URL(string: "https://example.com:3000"))
    #expect(RelayTarget(url: nonLoopback, sshPaneID: "pane-a") == nil)
  }

  @Test func relayRequestEncodesLoopbackAndSSH() throws {
    let loopback = RelayTarget.loopback(host: "localhost", port: 3000).relayRequest
    #expect(loopback["op"] as? String == "relay")
    let loopbackTarget = try #require(loopback["target"] as? [String: Any])
    #expect(loopbackTarget["kind"] as? String == "loopback")
    #expect(loopbackTarget["host"] as? String == "localhost")
    #expect(loopbackTarget["port"] as? Int == 3000)
    #expect(loopbackTarget["paneID"] == nil)

    let ssh = RelayTarget.ssh(paneID: "ssh-1", host: "localhost", port: 5173).relayRequest
    #expect(ssh["op"] as? String == "relay")
    let sshTarget = try #require(ssh["target"] as? [String: Any])
    #expect(sshTarget["kind"] as? String == "ssh")
    #expect(sshTarget["paneID"] as? String == "ssh-1")
    #expect(sshTarget["host"] as? String == "localhost")
    #expect(sshTarget["port"] as? Int == 5173)
  }
}
