import Foundation
import IbudoCore

extension SSHPaneLaunchIdentity {
  static func testProfile(
    address: String = "prod",
    username: String? = nil,
    port: UInt16? = nil
  ) -> Self {
    try! Self(
      profile: SSHProfile(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        displayName: address, address: address, username: username, port: port,
        createdAt: .distantPast, updatedAt: .distantPast))
  }
}
