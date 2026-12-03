import Foundation
import IbudoCore

public struct SSHProfileRootSearchSource: Sendable {
  private let profiles: [SSHProfile]
  private let allowsConnect: Bool
  private let allowsEdit: Bool
  private let allowsDelete: Bool

  public init(
    profiles: [SSHProfile], allowsConnect: Bool = true, allowsEdit: Bool = true,
    allowsDelete: Bool = true
  ) {
    self.profiles = profiles
    self.allowsConnect = allowsConnect
    self.allowsEdit = allowsEdit
    self.allowsDelete = allowsDelete
  }

  public func rows(context: RootSearchContext) -> [RootSearchRow] {
    profiles.map { profile in
      let searchProjection = SSHProfileSearchProjection(profile: profile)
      let actionVocabulary = "connect to ssh profile"
      let endpoint = profile.port.map { "\(profile.address):\($0)" } ?? profile.address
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
        primaryAction: RootSearchAction(
          title: "Connect",
          actionID: "ssh.connect_profile",
          payload: ["profile_id": .string(profile.id.uuidString)],
          enabled: allowsConnect
        ),
        secondaryActions: [
          RootSearchAction(
            title: "Edit", actionID: "ssh.edit_profile",
            payload: ["profile_id": .string(profile.id.uuidString)], enabled: allowsEdit),
          RootSearchAction(
            title: "Delete", actionID: "ssh.delete_profile",
            payload: [
              "profile_id": .string(profile.id.uuidString),
              "expected_revision": .string(String(profile.profileRevision)),
            ], enabled: allowsDelete),
        ],
        searchableText: searchableValues(for: searchProjection)
          + (profile.port.map { " \($0)" } ?? "") + " \(actionVocabulary)"
      )
    }
  }

  private func searchableValues(for profile: SSHProfileSearchProjection) -> String {
    ([
      profile.displayName,
      profile.username,
      profile.address,
      profile.literalImportedAlias,
    ].compactMap { $0 } + profile.tags).joined(separator: " ")
  }
}
