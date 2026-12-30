import Foundation

public enum RemoteServerStatus: String, Decodable, Sendable {
  case connecting
  case connected
  case offline
  case off
}

public enum RemoteServerPhase: String, Sendable {
  case connect
  case pair
  case findServer
  case checkVersion
}

public struct RemoteServerReason: Decodable, Sendable {
  public let code: String
}

public struct RemoteServerEndpoint: Decodable, Sendable {
  public let socketPath: String
  public let epoch: String
}

public enum RemoteServerRoute: String, Sendable {
  case lan
  case vpn
  case ssh

  public var title: String {
    switch self {
    case .lan: "Local network"
    case .vpn: "VPN"
    case .ssh: "SSH"
    }
  }
}

/// One address of a server that was added with a code.
public struct RemoteServerRouteState: Hashable, Identifiable, Sendable {
  public enum Status: String, Sendable {
    case inUse = "in_use"
    case ready
    case unreachable
  }

  public let kind: RemoteServerRoute
  /// Nil while the server is off.
  public let status: Status?
  public let address: String
  public var id: [String] { [kind.rawValue, address] }
}

public struct RemoteServerRow: Decodable, Identifiable, Sendable {
  public let id: UUID
  public let profileID: UUID?
  public let displayName: String
  public let color: String?
  public let deviceKind: String?
  public let installationID: String
  public let disabled: Bool?
  public let status: RemoteServerStatus
  public let reason: RemoteServerReason?
  public let profileLabel: String?
  public let target: String?
  public let hostname: String?
  public let protocolVersion: Int?
  public let minimumProtocolVersion: Int?
  public let build: String?
  public let serverVersion: String?
  public let endpoint: RemoteServerEndpoint?
  // Kept as text: a route this app does not know must not fail the whole list.
  private let routeName: String?
  private let listedRoutes: [ListedRoute]?

  private struct ListedRoute: Decodable, Sendable {
    let kind: String
    let status: String?
    let address: String?
  }

  private enum CodingKeys: String, CodingKey {
    case id, profileID, displayName, color, deviceKind, installationID, disabled, status, reason
    case profileLabel, target, hostname, protocolVersion, minimumProtocolVersion, build
    case serverVersion, endpoint
    case routeName = "route"
    case listedRoutes = "routes"
  }

  public var route: RemoteServerRoute? { routeName.flatMap(RemoteServerRoute.init(rawValue:)) }
  public var isEnabled: Bool { disabled != true && status != .off }

  /// In the order the server lists them. One with a kind or status this app does not know is left
  /// out.
  public var routes: [RemoteServerRouteState] {
    (listedRoutes ?? []).compactMap { listed in
      let status = listed.status.flatMap(RemoteServerRouteState.Status.init(rawValue:))
      guard let kind = RemoteServerRoute(rawValue: listed.kind), let address = listed.address,
        status != nil || listed.status == nil
      else { return nil }
      return RemoteServerRouteState(kind: kind, status: status, address: address)
    }
  }
}

public struct RemoteServersSnapshot: Decodable, Sendable {
  public struct Local: Decodable, Sendable {
    public let hostname: String
    public let deviceKind: String?
    public let protocolVersion: Int
    public let minimumProtocolVersion: Int?
    public let build: String?
    public let serverVersion: String?
  }

  public let local: Local
  public let servers: [RemoteServerRow]
  public let colorPalette: [String]?
}

public enum ServerDeviceKind: String, Sendable {
  case laptop
  case desktop
  case mini
  case studio
  case pro
  case server

  public init(reported: String?) {
    self = reported.flatMap(Self.init(rawValue:)) ?? .server
  }

  public var symbolName: String {
    switch self {
    case .laptop: "macbook"
    case .desktop: "desktopcomputer"
    case .mini: "macmini"
    case .studio: "macstudio"
    case .pro: "macpro.gen3"
    case .server: "server.rack"
    }
  }
}

public struct RemoteServerColor: Equatable, Sendable {
  private let rgb: UInt32

  public init?(hex: String) {
    guard hex.utf8.count == 7, hex.hasPrefix("#"),
      hex.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }),
      let rgb = UInt32(hex.dropFirst(), radix: 16)
    else { return nil }
    self.rgb = rgb
  }

  public init(red: Double, green: Double, blue: Double) {
    func byte(_ component: Double) -> UInt32 {
      UInt32((min(max(component, 0), 1) * 255).rounded())
    }
    rgb = (byte(red) << 16) | (byte(green) << 8) | byte(blue)
  }

  public var hex: String { String(format: "#%06X", rgb) }
  public var red: Double { Double((rgb >> 16) & 255) / 255 }
  public var green: Double { Double((rgb >> 8) & 255) / 255 }
  public var blue: Double { Double(rgb & 255) / 255 }

  public var usesDarkText: Bool {
    func linear(_ component: Double) -> Double {
      component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
    }
    let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    // Choose whichever of black or white has the higher WCAG contrast ratio.
    return (luminance + 0.05) / 0.05 >= 1.05 / (luminance + 0.05)
  }
}
