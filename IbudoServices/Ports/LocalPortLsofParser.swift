import Foundation
import IbudoCore

public enum LocalPortLsofParser {
  public static func parse(_ data: Data) -> Result<[LocalPortListener], LocalPortLsofParseError> {
    guard let output = String(data: data, encoding: .utf8) else {
      return .failure(LocalPortLsofParseError(message: "lsof output is not valid UTF-8."))
    }

    var state = LocalPortLsofParseState()
    state.parse(output)
    let listeners = state.listeners()
    if listeners.isEmpty && state.endpointRecordCount > 0 {
      return .failure(LocalPortLsofParseError(message: "lsof output did not contain valid listener endpoints."))
    }
    return .success(listeners)
  }
}

public struct LocalPortLsofParseError: Error, Equatable, CustomStringConvertible {
  public let message: String

  public var description: String {
    message
  }

  public init(message: String) {
    self.message = message
  }
}

private struct LocalPortLsofParseState {
  private var currentAddressFamily: LocalPortAddressFamily = .unknown
  private var currentPID: Int?
  private var currentCommandName: String?
  private var listenersByKey: [LocalPortListenerKey: LocalPortListenerDraft] = [:]
  private(set) var endpointRecordCount = 0

  mutating func parse(_ output: String) {
    for record in output.split(whereSeparator: { $0 == "\n" || $0 == "\0" }).map(String.init) {
      guard let field = record.first else {
        continue
      }

      let value = String(record.dropFirst())
      switch field {
      case "p":
        currentAddressFamily = .unknown
        currentPID = Self.pid(from: value)
        currentCommandName = nil
      case "f":
        currentAddressFamily = .unknown
      case "t":
        currentAddressFamily = value == "IPv6" ? .ipv6 : value == "IPv4" ? .ipv4 : .unknown
      case "c":
        currentCommandName = value.isEmpty ? nil : value
      case "n":
        endpointRecordCount += 1
        addEndpoint(value)
      default:
        continue
      }
    }
  }

  func listeners() -> [LocalPortListener] {
    listenersByKey.values
      .map(\.listener)
      .sorted(by: Self.sortsBefore)
  }

  private mutating func addEndpoint(_ value: String) {
    guard var endpoint = LocalPortEndpointParser.parse(value) else {
      return
    }

    if endpoint.endpoint.bindAddress == "*" {
      endpoint.endpoint = LocalPortEndpoint(
        bindAddress: "*", addressFamily: currentAddressFamily, scope: .wildcard)
    }
    let key = LocalPortListenerKey(
      port: endpoint.port,
      pid: currentPID,
      commandName: currentCommandName
    )
    var draft = listenersByKey[key] ?? LocalPortListenerDraft(
      port: endpoint.port,
      pid: currentPID,
      commandName: currentCommandName
    )
    draft.add(endpoint.endpoint)
    listenersByKey[key] = draft
  }

  private static func pid(from value: String) -> Int? {
    guard let pid = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 else {
      return nil
    }
    return pid
  }

  private static func sortsBefore(_ left: LocalPortListener, _ right: LocalPortListener) -> Bool {
    if left.port != right.port {
      return left.port < right.port
    }

    let leftLabel = left.process.executableLabel ?? left.process.lsofCommandName ?? ""
    let rightLabel = right.process.executableLabel ?? right.process.lsofCommandName ?? ""
    if leftLabel != rightLabel {
      return leftLabel < rightLabel
    }

    let leftPID = left.process.pid ?? Int.max
    let rightPID = right.process.pid ?? Int.max
    if leftPID != rightPID {
      return leftPID < rightPID
    }

    return endpointSortKey(left.endpoints) < endpointSortKey(right.endpoints)
  }

  private static func endpointSortKey(_ endpoints: [LocalPortEndpoint]) -> String {
    endpoints.map(\.identityComponent).sorted().joined(separator: "|")
  }
}

private struct LocalPortListenerKey: Hashable {
  let port: Int
  let pid: Int?
  let commandName: String?
}

private struct LocalPortListenerDraft {
  let port: Int
  let pid: Int?
  let commandName: String?
  private var endpointsByIdentity: [String: LocalPortEndpoint] = [:]

  init(port: Int, pid: Int?, commandName: String?) {
    self.port = port
    self.pid = pid
    self.commandName = commandName
  }

  var listener: LocalPortListener {
    LocalPortListener(
      port: port,
      endpoints: endpointsByIdentity.values.sorted(by: Self.sortsBefore),
      process: LocalPortProcessMetadata(
        pid: pid,
        lsofCommandName: commandName,
        executableLabel: nil,
        commandSummary: nil,
        quality: pid == nil && commandName == nil ? .unavailable : .partial
      )
    )
  }

  mutating func add(_ endpoint: LocalPortEndpoint) {
    endpointsByIdentity[endpoint.identityComponent] = endpoint
  }

  private static func sortsBefore(_ left: LocalPortEndpoint, _ right: LocalPortEndpoint) -> Bool {
    left.identityComponent < right.identityComponent
  }
}

private enum LocalPortEndpointParser {
  static func parse(_ value: String) -> (port: Int, endpoint: LocalPortEndpoint)? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.isEmpty == false else {
      return nil
    }

    let endpoint = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? trimmed
    let parts: (address: String, port: String)?
    if endpoint.hasPrefix("[") {
      parts = bracketedIPv6Parts(endpoint)
    } else {
      parts = hostPortParts(endpoint)
    }

    guard let parts,
      let port = Int(parts.port),
      port > 0,
      port <= 65_535,
      parts.address.isEmpty == false
    else {
      return nil
    }

    return (port, normalizedEndpoint(parts.address))
  }

  private static func bracketedIPv6Parts(_ endpoint: String) -> (address: String, port: String)? {
    guard let closeBracket = endpoint.firstIndex(of: "]") else {
      return nil
    }

    let afterBracket = endpoint.index(after: closeBracket)
    guard afterBracket < endpoint.endIndex, endpoint[afterBracket] == ":" else {
      return nil
    }

    return (
      String(endpoint[endpoint.index(after: endpoint.startIndex)..<closeBracket]),
      String(endpoint[endpoint.index(after: afterBracket)...])
    )
  }

  private static func hostPortParts(_ endpoint: String) -> (address: String, port: String)? {
    guard let separator = endpoint.lastIndex(of: ":") else {
      return nil
    }

    let address = String(endpoint[..<separator])
    let port = String(endpoint[endpoint.index(after: separator)...])
    guard address.contains(":") == false else {
      return nil
    }

    return (address, port)
  }

  private static func normalizedEndpoint(_ address: String) -> LocalPortEndpoint {
    let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
    return LocalPortEndpoint(
      bindAddress: trimmedAddress,
      addressFamily: addressFamily(for: trimmedAddress),
      scope: scope(for: trimmedAddress)
    )
  }

  private static func addressFamily(for address: String) -> LocalPortAddressFamily {
    if address == "*" {
      return .unknown
    }
    if address.contains(":") {
      return .ipv6
    }
    if Self.ipv4Octets(address) != nil {
      return .ipv4
    }
    if address.rangeOfCharacter(from: .letters) != nil {
      return .hostname
    }
    return .unknown
  }

  private static func scope(for address: String) -> LocalPortEndpointScope {
    if address == "*" || address == "0.0.0.0" || address == "::" {
      return .wildcard
    }
    if address == "::1" || address.lowercased() == "localhost" {
      return .loopback
    }
    if let octets = ipv4Octets(address), octets.first == 127 {
      return .loopback
    }
    if addressFamily(for: address) == .unknown {
      return .unknown
    }
    return .interface
  }

  private static func ipv4Octets(_ address: String) -> [Int]? {
    let parts = address.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else {
      return nil
    }

    var octets: [Int] = []
    for part in parts {
      guard let octet = Int(part), octet >= 0, octet <= 255 else {
        return nil
      }
      octets.append(octet)
    }
    return octets
  }
}
