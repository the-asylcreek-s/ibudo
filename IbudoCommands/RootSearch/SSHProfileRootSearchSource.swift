import Foundation
import IbudoCore

public struct SSHProfileRootSearchSource: Sendable {
  private let profiles: [SSHProfile]

  public init(profiles: [SSHProfile]) {
    self.profiles = profiles
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    profiles.map { profile in
      let port = profile.port ?? 22
      let endpoint = "\(profile.address):\(port)"
      let subtitle = profile.username.map { "\($0)@\(endpoint)" } ?? endpoint
      return RootSearchRow(
        id: "ssh-profile:\(profile.id.uuidString)",
        kind: .ssh,
        title: "Connect to #\(profile.displayName)",
        subtitle: subtitle,
        category: ActionCategory.ssh.rawValue,
        typeLabel: RootSearchResultKind.ssh.typeLabel,
        actionID: nil,
        context: .workspaceTab,
        shortcutLabel: nil,
        primaryAction: RootSearchAction(
          title: "Connect",
          actionID: "ssh.connect_profile",
          payload: ["profile_id": .string(profile.id.uuidString)],
          enabled: true
        ),
        secondaryActions: [],
        searchableText: [
          profile.displayName,
          profile.username,
          profile.address,
          String(port),
          profile.sourceProvenance?.hostSelector,
          profile.tags.joined(separator: " "),
        ]
        .compactMap { $0 }
        .joined(separator: " ")
      )
    }
  }
}
