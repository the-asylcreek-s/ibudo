import Foundation

/// Where a viewer-side relay connection ends up on the owner.
public enum RelayTarget: Hashable, Sendable {
  /// `localhost`, `127.0.0.1` and `[::1]` share one case value with the host `localhost`.
  /// Other `127.x.y.z` addresses keep their own host.
  case loopback(host: String, port: UInt16)

  /// Accepts what `BrowserURLPolicy` treats as loopback, with an explicit or scheme-default port.
  public init?(url: URL) {
    guard let scheme = url.scheme?.lowercased(),
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      var host = components.host?.lowercased()
    else { return nil }
    if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    let defaultPort = ["http": 80, "https": 443][scheme]
    guard let value = components.port ?? defaultPort, let port = UInt16(exactly: value), port > 0
    else { return nil }
    switch host {
    case "localhost", "::1", "127.0.0.1":
      self = .loopback(host: "localhost", port: port)
    default:
      guard Self.isIPv4Loopback(host) else { return nil }
      self = .loopback(host: host, port: port)
    }
  }

  public var port: UInt16 {
    switch self {
    case .loopback(_, let port): port
    }
  }

  private static func isIPv4Loopback(_ host: String) -> Bool {
    let octets = host.split(separator: ".", omittingEmptySubsequences: false)
    guard octets.count == 4, octets[0] == "127" else { return false }
    return octets.allSatisfy {
      $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) && UInt8($0) != nil
    }
  }
}

extension URL {
  /// The same URL with only the port replaced.
  public func replacingPort(_ port: UInt16) -> URL? {
    guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
      return nil
    }
    components.port = Int(port)
    return components.url
  }
}
