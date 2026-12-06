import Foundation
import IbudoCore

public struct SSHProfileRootSearchSource: Sendable {
  private let profiles: [SSHProfile]
  private let connectRefusal: ActionUnavailable?
  private let editRefusal: ActionUnavailable?
  private let deleteRefusal: ActionUnavailable?

  /// A refusal disables the action and carries its reason onto the row.
  public init(
    profiles: [SSHProfile], connectRefusal: ActionUnavailable? = nil,
    editRefusal: ActionUnavailable? = nil, deleteRefusal: ActionUnavailable? = nil
  ) {
    self.profiles = profiles
    self.connectRefusal = connectRefusal
    self.editRefusal = editRefusal
    self.deleteRefusal = deleteRefusal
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
          payload: [
            "profile_id": .string(profile.id.uuidString),
            "expected_revision": .string(String(profile.profileRevision)),
          ],
          refusal: connectRefusal
        ),
        secondaryActions: [
          RootSearchAction(
            title: "Edit", actionID: "ssh.edit_profile",
            payload: ["profile_id": .string(profile.id.uuidString)], refusal: editRefusal),
          RootSearchAction(
            title: "Delete", actionID: "ssh.delete_profile",
            payload: [
              "profile_id": .string(profile.id.uuidString),
              "expected_revision": .string(String(profile.profileRevision)),
            ], refusal: deleteRefusal),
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
