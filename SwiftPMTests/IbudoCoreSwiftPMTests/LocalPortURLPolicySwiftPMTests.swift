import IbudoCore
import XCTest

final class LocalPortURLPolicySwiftPMTests: XCTestCase {
  func testWildcardAndIPv6ListenersUseReachableLoopbackURLs() {
    for (address, family, expected) in [
      ("*", LocalPortAddressFamily.unknown, "http://127.0.0.1:3000"),
      ("*", .ipv6, "http://[::1]:3000"),
      ("0.0.0.0", .ipv4, "http://127.0.0.1:3000"),
      ("::", .ipv6, "http://[::1]:3000"),
      ("::1", .ipv6, "http://[::1]:3000"),
      ("2001:db8::1", .ipv6, "http://[2001:db8::1]:3000"),
      ("192.168.1.4", .ipv4, "http://192.168.1.4:3000"),
    ] {
      let listener = LocalPortListener(
        port: 3000,
        endpoints: [
          LocalPortEndpoint(bindAddress: address, addressFamily: family)
        ])
      XCTAssertEqual(LocalPortURLPolicy.url(for: listener)?.absoluteString, expected)
    }
  }

  func testURLChoiceIsStableAndPrefersLoopbackWithoutInferringTLS() {
    let endpoints = ["192.168.1.3", "::1", "127.0.0.1"].map {
      LocalPortEndpoint(bindAddress: $0)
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
            port: port, endpoints: [LocalPortEndpoint(bindAddress: "127.0.0.1")])))
    }
    for address in [
      "", "999.1.1.1", "localhost/evil", "user@host", "example.com", "::evil", "127.0.0.1?x",
    ] {
      XCTAssertNil(
        LocalPortURLPolicy.url(
          for: LocalPortListener(
            port: 3000, endpoints: [LocalPortEndpoint(bindAddress: address)])))
    }
  }
}
