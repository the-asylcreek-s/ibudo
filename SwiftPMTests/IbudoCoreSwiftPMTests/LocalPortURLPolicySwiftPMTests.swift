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
}
