import Darwin
import Foundation

public enum LocalPortURLPolicy {
  public static func url(for listener: LocalPortListener) -> URL? {
    guard (1...65535).contains(listener.port) else { return nil }
    let hosts = listener.endpoints.compactMap(host).sorted {
      if $0.priority != $1.priority { return $0.priority < $1.priority }
      return $0.value < $1.value
    }
    guard let host = hosts.first else { return nil }
    return URL(string: "http://\(host.value):\(listener.port)")
  }

  private static func host(_ endpoint: LocalPortEndpoint) -> (value: String, priority: Int)? {
    let address = endpoint.bindAddress
    if address == "*", endpoint.addressFamily == .ipv6 { return ("[::1]", 1) }
    if address == "*" || address == "0.0.0.0" {
      return ("127.0.0.1", 0)
    }
    if address == "::" { return ("[::1]", 1) }
    var ipv4 = in_addr()
    if inet_pton(AF_INET, address, &ipv4) == 1 {
      return (address, address.hasPrefix("127.") ? 0 : 2)
    }
    var ipv6 = in6_addr()
    if inet_pton(AF_INET6, address, &ipv6) == 1 {
      return ("[\(address)]", address == "::1" ? 1 : 3)
    }
    return nil
  }
}
