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

  /// Databases and brokers: a page cannot speak their protocols, and a forward could point a local
  /// tool or test run at the remote one.
  private static let unforwardedPorts: Set<Int> = [3306, 5432, 5672, 6379, 11211, 27017]
  /// Apple services that run on both Macs, and Ibudo itself, which would forward its own forwards.
  private static let unforwardedCommands: Set<String> = [
    "AirPlay Receiver", "ControlCenter", "rapportd", "Ibudo", "IbudoDebug",
  ]

  /// The listed ports a page on that host may call. Ports below 1024 cannot be bound here.
  public static func pageForwards(
    for listeners: [LocalPortListener], sshPaneID: String?
  ) -> [RelayTarget] {
    listeners.compactMap { listener in
      guard listener.port >= 1024, !unforwardedPorts.contains(listener.port),
        !unforwardedCommands.contains(listener.command ?? ""), let url = url(for: listener)
      else { return nil }
      return RelayTarget(url: url, sshPaneID: sshPaneID)
    }
  }

  /// Ports where one server answers `127.0.0.1` and another answers `::1`. Docker's proxies for one
  /// port, one per address family, count as one server.
  public static func splitPorts(in listeners: [LocalPortListener]) -> Set<UInt16> {
    let isProxy = { (listener: LocalPortListener) in listener.command == "docker-proxy" }
    let proxies = Dictionary(grouping: listeners.filter(isProxy), by: \.port).map {
      LocalPortListener(port: $0.key, endpoints: $0.value.flatMap(\.endpoints))
    }
    var hosts: [UInt16: Set<String>] = [:]
    for listener in listeners.filter({ !isProxy($0) }) + proxies {
      guard let target = url(for: listener).flatMap({ RelayTarget(url: $0) }) else { continue }
      hosts[target.port, default: []].insert(target.host)
    }
    return Set(hosts.filter { $0.value.count > 1 }.keys)
  }

  private static func host(_ endpoint: LocalPortEndpoint) -> (value: String, priority: Int)? {
    let address = endpoint.address
    if address == "*", endpoint.ipv6 == true { return ("[::1]", 1) }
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
