import IbudoCore
import XCTest

final class LocalPortURLPolicySwiftPMTests: XCTestCase {
  func testWildcardAndIPv6ListenersUseReachableLoopbackURLs() {
    for (address, ipv6, expected) in [
      ("*", false, "http://127.0.0.1:3000"),
      ("*", true, "http://[::1]:3000"),
      ("0.0.0.0", false, "http://127.0.0.1:3000"),
      ("::", true, "http://[::1]:3000"),
      ("::1", true, "http://[::1]:3000"),
      ("2001:db8::1", true, "http://[2001:db8::1]:3000"),
      ("192.168.1.4", false, "http://192.168.1.4:3000"),
    ] {
      let listener = LocalPortListener(
        port: 3000,
        endpoints: [
          LocalPortEndpoint(address: address, ipv6: ipv6)
        ])
      XCTAssertEqual(LocalPortURLPolicy.url(for: listener)?.absoluteString, expected)
    }
  }

  func testURLChoiceIsStableAndPrefersLoopbackWithoutInferringTLS() {
    let endpoints = ["192.168.1.3", "::1", "127.0.0.1"].map {
      LocalPortEndpoint(address: $0)
    }
    for ordered in [endpoints, endpoints.reversed()] {
      XCTAssertEqual(
        LocalPortURLPolicy.url(for: LocalPortListener(port: 443, endpoints: ordered))?
          .absoluteString, "http://127.0.0.1:443")
    }
  }

  func testInvalidPortsAndNonNumericOrMalformedHostsHaveNoURL() {
    for port in [0, -1, 65536] {
      XCTAssertNil(
        LocalPortURLPolicy.url(
          for: LocalPortListener(
            port: port, endpoints: [LocalPortEndpoint(address: "127.0.0.1")])))
    }
    for address in [
      "", "999.1.1.1", "localhost/evil", "user@host", "example.com", "::evil", "127.0.0.1?x",
    ] {
      XCTAssertNil(
        LocalPortURLPolicy.url(
          for: LocalPortListener(
            port: 3000, endpoints: [LocalPortEndpoint(address: address)])))
    }
  }

  func testSplitPortsAreThoseTwoServersShareAcrossAddresses() {
    func listener(_ port: Int, _ pid: Int, _ addresses: String..., command: String? = nil)
      -> LocalPortListener
    {
      LocalPortListener(
        port: port, pid: pid, command: command,
        endpoints: addresses.map { LocalPortEndpoint(address: $0, ipv6: $0.contains(":")) })
    }
    XCTAssertEqual(
      LocalPortURLPolicy.splitPorts(in: [
        listener(3000, 1, "127.0.0.1"), listener(3000, 2, "::1"),
        // One server on both addresses, and two workers of one server.
        listener(4000, 3, "127.0.0.1", "::1"), listener(5000, 4, "*"), listener(5000, 5, "*"),
        // Another server on the network address only.
        listener(6000, 6, "127.0.0.1"), listener(6000, 7, "192.168.1.4"),
        // Docker runs one proxy per address family for a published port.
        listener(7000, 8, "0.0.0.0", command: "docker-proxy"),
        listener(7000, 9, "::", command: "docker-proxy"),
        // A container on one address, another server on the other.
        listener(8000, 10, "127.0.0.1", command: "docker-proxy"), listener(8000, 11, "::1"),
      ]), [3000, 8000])
  }

  func testPageForwardsSkipPortsAPageCannotUse() {
    func listener(_ port: Int, _ command: String? = nil, address: String = "*", ipv6: Bool = false)
      -> LocalPortListener
    {
      LocalPortListener(
        port: port, command: command,
        endpoints: [LocalPortEndpoint(address: address, ipv6: ipv6)])
    }
    let skipped = [
      listener(80), listener(1023), listener(3306), listener(5432), listener(5672),
      listener(6379), listener(11211), listener(27017), listener(5000, "AirPlay Receiver"),
      listener(7000, "ControlCenter"), listener(49152, "rapportd"), listener(8001, "Ibudo"),
      listener(8002, "IbudoDebug"), listener(8003, address: "192.168.1.4"),
    ]
    XCTAssertEqual(LocalPortURLPolicy.pageForwards(for: skipped, sshPaneID: "ssh"), [])
    let kept = [
      listener(1024), listener(5000, "python3"), listener(8080, "node", ipv6: true),
      listener(9000, address: "::1", ipv6: true), listener(9001, address: "::", ipv6: true),
    ]
    XCTAssertEqual(
      LocalPortURLPolicy.pageForwards(for: kept, sshPaneID: "ssh"),
      [
        .ssh(paneID: "ssh", host: "127.0.0.1", port: 1024),
        .ssh(paneID: "ssh", host: "127.0.0.1", port: 5000),
        .ssh(paneID: "ssh", host: "::1", port: 8080),
        .ssh(paneID: "ssh", host: "::1", port: 9000),
        .ssh(paneID: "ssh", host: "::1", port: 9001),
      ])
    XCTAssertEqual(
      LocalPortURLPolicy.pageForwards(for: [listener(3000)], sshPaneID: nil),
      [.loopback(host: "127.0.0.1", port: 3000)])
  }
}
