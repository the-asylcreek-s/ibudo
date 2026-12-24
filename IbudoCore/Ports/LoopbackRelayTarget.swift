import Foundation

/// Where a relay connection ends up (the owner Mac or an SSH pane's host).
public enum RelayTarget: Hashable, Sendable {
  /// `127.0.0.1` and `::1` keep their host, because two servers can share a port across them. The
  /// wildcards become `localhost`.
  case loopback(host: String, port: UInt16)
  case ssh(paneID: String, host: String, port: UInt16)

  /// Accepts `localhost`, `127.0.0.1`, `[::1]` and the wildcards `0.0.0.0` and `[::]` that dev
  /// servers print, with an explicit or scheme-default port.
  public init?(url: URL, sshPaneID: String? = nil) {
    guard let scheme = url.scheme?.lowercased(),
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      var host = components.host?.lowercased()
    else { return nil }
    if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    let defaultPort = ["http": 80, "https": 443][scheme]
    guard let value = components.port ?? defaultPort, let port = UInt16(exactly: value), port > 0
    else { return nil }
    guard ["localhost", "::1", "127.0.0.1", "0.0.0.0", "::"].contains(host) else { return nil }
    if host != "127.0.0.1", host != "::1" { host = "localhost" }
    if let sshPaneID {
      guard !sshPaneID.isEmpty else { return nil }
      self = .ssh(paneID: sshPaneID, host: host, port: port)
    } else {
      self = .loopback(host: host, port: port)
    }
  }

  public var port: UInt16 {
    switch self {
    case .loopback(_, let port), .ssh(_, _, let port): port
    }
  }

  public var host: String {
    switch self {
    case .loopback(let host, _), .ssh(_, let host, _): host
    }
  }

  /// The same port under another loopback host.
  public func on(host: String) -> RelayTarget {
    switch self {
    case .loopback(_, let port): .loopback(host: host, port: port)
    case .ssh(let paneID, _, let port): .ssh(paneID: paneID, host: host, port: port)
    }
  }

  public var sshPaneID: String? {
    guard case .ssh(let paneID, _, _) = self else { return nil }
    return paneID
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

/// What a URL needs before this Mac may open it.
public enum RelayedURL: Equatable, Sendable {
  /// It names no other host's port: open it as written.
  case notNeeded
  /// A relay serves it at this URL, which can equal the one asked about.
  case relayed(URL)
  /// It names a port this Mac cannot reach. Opening it as written could hit a local service.
  case failed
  /// The SSH pane it came through is closed, so its host cannot be reached.
  case sshPaneClosed

  /// Why nothing can open, or nil when something can.
  public var failureCode: String? {
    switch self {
    case .notNeeded, .relayed: nil
    case .failed: "relay_unavailable"
    case .sshPaneClosed: "ssh_pane_closed"
    }
  }
}

extension URL {
  /// The URL to open on this Mac: the relay's local port, and `localhost` for `[::1]`, `[::]` and
  /// `0.0.0.0` because the relay listens on `127.0.0.1` only.
  public func relayed(toLocalPort port: UInt16) -> URL? {
    guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else {
      return nil
    }
    components.port = Int(port)
    if let host = components.host, ["::1", "[::1]", "::", "[::]", "0.0.0.0"].contains(host) {
      components.host = "localhost"
    }
    return components.url
  }
}
