import Foundation

/// Where a relay connection ends up (the owner Mac or an SSH pane's host).
public enum RelayTarget: Hashable, Sendable {
  /// `localhost`, `127.0.0.1` and `[::1]` share one case value with the host `localhost`.
  case loopback(host: String, port: UInt16)
  case ssh(paneID: String, host: String, port: UInt16)

  /// Accepts `localhost`, `127.0.0.1` and `[::1]`, with an explicit or scheme-default port.
  public init?(url: URL, sshPaneID: String? = nil) {
    guard let scheme = url.scheme?.lowercased(),
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      var host = components.host?.lowercased()
    else { return nil }
    if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    let defaultPort = ["http": 80, "https": 443][scheme]
    guard let value = components.port ?? defaultPort, let port = UInt16(exactly: value), port > 0
    else { return nil }
    guard ["localhost", "::1", "127.0.0.1"].contains(host) else { return nil }
    if let sshPaneID {
      guard !sshPaneID.isEmpty else { return nil }
      self = .ssh(paneID: sshPaneID, host: "localhost", port: port)
    } else {
      self = .loopback(host: "localhost", port: port)
    }
  }

  public var port: UInt16 {
    switch self {
    case .loopback(_, let port), .ssh(_, _, let port): port
    }
  }

  public var relayRequest: [String: Any] {
    switch self {
    case .loopback(let host, let port):
      return ["op": "relay", "target": ["kind": "loopback", "host": host, "port": Int(port)]]
    case .ssh(let paneID, let host, let port):
      return [
        "op": "relay",
        "target": ["kind": "ssh", "paneID": paneID, "host": host, "port": Int(port)],
      ]
    }
  }
}

extension URL {
  /// The URL to open on the viewer: the relay's local port, and `localhost` for `[::1]` because
  /// the relay listens on `127.0.0.1` only.
  public func relayed(toLocalPort port: UInt16) -> URL? {
    guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
      return nil
    }
    components.port = Int(port)
    if let host = components.host, ["::1", "[::1]"].contains(host) { components.host = "localhost" }
    return components.url
  }

  /// The same URL with only the port replaced.
  public func replacingPort(_ port: UInt16) -> URL? {
    guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
      return nil
    }
    components.port = Int(port)
    return components.url
  }
}
