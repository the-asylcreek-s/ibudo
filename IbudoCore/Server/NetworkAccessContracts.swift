import Foundation

/// The reply of `network.read`. Times are RFC 3339 text.
public struct NetworkAccessState: Decodable, Sendable {
  public let enabled: Bool
  public let port: Int
  public let error: String?
  // Kept apart: an address of a kind this app does not know is left out, not a failed reply.
  private let reportedAddresses: [ReportedAddress]
  public let pairing: NetworkPairing?
  public let devices: [PairedDevice]

  private enum CodingKeys: String, CodingKey {
    case enabled, port, error, pairing, devices
    case reportedAddresses = "addresses"
  }

  private struct ReportedAddress: Decodable, Sendable {
    let address: String
    let kind: String
  }

  public var addresses: [NetworkAddress] {
    reportedAddresses.compactMap { reported in
      RemoteServerRoute(rawValue: reported.kind).map {
        NetworkAddress(address: reported.address, kind: $0)
      }
    }
  }
}

public struct NetworkAddress: Sendable {
  public let address: String
  public let kind: RemoteServerRoute
}

public struct NetworkPairing: Decodable, Sendable {
  public let expiresAt: String
}

public struct PairedDevice: Decodable, Identifiable, Sendable {
  public let id: String
  public let name: String
  public let deviceKind: String?
  public let addedAt: String
  public let lastSeenAt: String?
  public let connected: Bool
  // Kept as text: a route this app does not know must not fail the whole reply.
  private let routeName: String?

  private enum CodingKeys: String, CodingKey {
    case id, name, deviceKind, addedAt, lastSeenAt, connected
    case routeName = "route"
  }

  public var route: RemoteServerRoute? { routeName.flatMap(RemoteServerRoute.init(rawValue:)) }
}

public struct NetworkPairingCode: Decodable, Sendable {
  public let code: String
  public let address: String
  public let expiresAt: String
}
