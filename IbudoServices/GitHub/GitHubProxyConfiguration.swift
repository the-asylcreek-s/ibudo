import Foundation
import Network

/// Evaluated from the repository snapshot for each API destination, never process-wide state.
struct GitHubProxyConfiguration: Hashable {
  let scheme: String
  let host: String
  let port: UInt16
  let username: String?
  let password: String?

  static func resolve(environment: [String: String], destination: URL) throws -> Self? {
    guard let value = firstValue(environment, "HTTPS_PROXY", "https_proxy") else { return nil }
    guard let host = destination.host else { throw GitHubHTTPFailure.invalidRequest }
    if bypasses(host: host, port: destination.port ?? 443,
      rules: firstValue(environment, "NO_PROXY", "no_proxy") ?? "") { return nil }
    let address = value.contains("://") ? value : "http://" + value
    guard let url = URLComponents(string: address),
      let scheme = url.scheme?.lowercased(), ["http", "https", "socks5", "socks5h"].contains(scheme),
      let rawHost = url.host, !rawHost.isEmpty,
      !rawHost.contains(where: { $0.isWhitespace }), url.query == nil, url.fragment == nil,
      url.path.isEmpty || url.path == "/",
      let port = UInt16(exactly: url.port ?? (scheme == "https" ? 443 : scheme == "http" ? 80 : 1080)),
      port > 0
    else { throw GitHubHTTPFailure.unsupportedNetworkConfiguration }
    return Self(scheme: scheme, host: unbracket(rawHost), port: port,
      username: url.user, password: url.password)
  }

  func networkConfiguration(tlsOptions: NWProtocolTLS.Options? = nil) -> ProxyConfiguration {
    let endpoint = NWEndpoint.hostPort(host: .init(host), port: .init(rawValue: port)!)
    var proxy: ProxyConfiguration
    if scheme == "socks5" || scheme == "socks5h" {
      proxy = ProxyConfiguration(socksv5Proxy: endpoint)
    } else {
      proxy = ProxyConfiguration(httpCONNECTProxy: endpoint,
        tlsOptions: scheme == "https" ? (tlsOptions ?? NWProtocolTLS.Options()) : nil)
    }
    proxy.allowFailover = false
    if let username { proxy.applyCredential(username: username, password: password ?? "") }
    return proxy
  }

  private static func firstValue(_ environment: [String: String], _ keys: String...) -> String? {
    keys.compactMap { environment[$0] }.first { !$0.isEmpty }
  }

  // Match Go/gh's NO_PROXY rules without DNS lookups: CIDRs apply only to literal IPs.
  static func bypasses(host: String, port: Int, rules: String) -> Bool {
    let host = unbracket(host).lowercased()
    let address = ipBytes(host)
    if host == "localhost" || address.map(isLoopback) == true { return true }
    for entry in rules.split(separator: ",") {
      var rule = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if rule == "*" { return true }
      if rule.contains("/") {
        let parts = rule.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count == 2, let network = ipBytes(String(parts[0])),
          let bits = Int(parts[1]), let address,
          contains(address, network: network, prefix: bits) { return true }
        continue
      }
      if rule.hasPrefix("["), let end = rule.firstIndex(of: "]") {
        let suffix = rule[rule.index(after: end)...]
        guard suffix.isEmpty || suffix == ":\(port)" else { continue }
        rule = String(rule[rule.index(after: rule.startIndex)..<end])
      } else if rule.filter({ $0 == ":" }).count == 1,
        let colon = rule.lastIndex(of: ":") {
        guard rule[rule.index(after: colon)...] == String(port) else { continue }
        rule = String(rule[..<colon])
      }
      if let literal = ipBytes(rule) {
        if literal == address { return true }
        continue
      }
      guard address == nil, !rule.isEmpty, !rule.contains(":") else { continue }
      if rule.hasPrefix("*.") { rule.removeFirst() }
      let subdomainsOnly = rule.hasPrefix(".")
      let domain = subdomainsOnly ? String(rule.dropFirst()) : rule
      guard !domain.isEmpty, !domain.contains(where: { "*/?#@".contains($0) || $0.isWhitespace }) else { continue }
      // URL applies the same IDNA conversion as the destination URL.
      guard let domain = URL(string: "https://" + domain)?.host?.lowercased() else { continue }
      if (!subdomainsOnly && host == domain) || host.hasSuffix("." + domain) { return true }
    }
    return false
  }

  private static func unbracket(_ host: String) -> String {
    host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
  }

  private static func ipBytes(_ host: String) -> [UInt8]? {
    if let address = IPv4Address(host) { return Array(address.rawValue) }
    if let address = IPv6Address(host) {
      let bytes = Array(address.rawValue)
      if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 255, bytes[11] == 255 {
        return Array(bytes.suffix(4))
      }
      return bytes
    }
    return nil
  }

  private static func isLoopback(_ bytes: [UInt8]) -> Bool {
    bytes.count == 4 ? bytes[0] == 127 : bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
  }

  private static func contains(_ address: [UInt8], network: [UInt8], prefix: Int) -> Bool {
    guard address.count == network.count, (0...network.count * 8).contains(prefix) else { return false }
    for bit in 0..<prefix {
      let mask: UInt8 = 1 << (7 - bit % 8)
      if address[bit / 8] & mask != network[bit / 8] & mask { return false }
    }
    return true
  }
}
