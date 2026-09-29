import Foundation
import IbudoCore

enum SSHProfileActionConfirmation {
  private static let commandDomain = "ibudo.ssh.profile.command.v1"
  private static let deleteDomain = "ibudo.ssh.profile.delete.v1"
  private static let conflictDomain = "ibudo.ssh.profile.conflict.v1"

  static func commandID(
    actionID: ActionID,
    profileID: UUID? = nil,
    revision: SSHProfileRevision? = nil,
    token: String? = nil,
    draft: SSHProfileEditableDraft? = nil
  ) -> ActionConfirmationID {
    digest(
      domain: commandDomain,
      actionID: actionID,
      profileID: profileID,
      revision: revision,
      token: token,
      draft: draft
    )
  }

  static func deleteID(
    actionID: ActionID,
    profileID: UUID,
    revision: SSHProfileRevision? = nil,
    token: String? = nil
  ) -> ActionConfirmationID {
    digest(
      domain: deleteDomain,
      actionID: actionID,
      profileID: profileID,
      revision: revision,
      token: token,
      draft: nil
    )
  }

  static func conflictID(
    actionID: ActionID,
    profileID: UUID,
    revision: SSHProfileRevision? = nil,
    token: String? = nil,
    draft: SSHProfileEditableDraft? = nil,
    favorite: Bool? = nil
  ) -> ActionConfirmationID {
    var frames = Frames()
    frames.append(conflictDomain)
    frames.append(actionID.rawValue)
    frames.append(profileID.uuidString.lowercased())
    frames.append(revision.map { String($0.rawValue) })
    frames.append(token)
    frames.append(favorite.map { $0 ? "true" : "false" })
    if let draft { frames.append(draft) } else { frames.appendNil() }
    return confirmationID(for: frames.data)
  }

  private static func digest(
    domain: String,
    actionID: ActionID,
    profileID: UUID?,
    revision: SSHProfileRevision?,
    token: String?,
    draft: SSHProfileEditableDraft?
  ) -> ActionConfirmationID {
    var frames = Frames()
    frames.append(domain)
    frames.append(actionID.rawValue)
    frames.append(profileID?.uuidString.lowercased())
    frames.append(revision.map { String($0.rawValue) })
    frames.append(token)
    if let draft { frames.append(draft) } else { frames.appendNil() }
    return confirmationID(for: frames.data)
  }

  private static func confirmationID(for data: Data) -> ActionConfirmationID {
    let digest = SSHProfileSHA256.hash(data).map { String(format: "%02x", $0) }.joined()
    return "ssh-profile-v1-\(digest)"
  }
}

private struct Frames {
  private(set) var data = Data()

  mutating func append(_ value: String?) {
    guard let value else {
      appendNil()
      return
    }
    data.append(1)
    let bytes = Array(value.utf8)
    appendLength(bytes.count)
    data.append(contentsOf: bytes)
  }

  mutating func appendNil() {
    data.append(0)
  }

  mutating func append(_ draft: SSHProfileEditableDraft) {
    append(draft.displayName)
    append(draft.address)
    append(draft.username)
    append(draft.port.map(String.init))
    append(draft.identityFilePaths)
    append(draft.tags)
    append(draft.isFavorite ? "true" : "false")
    append(draft.identitiesOnly?.rawValue)
    append(draft.addKeysToAgent?.rawValue)
    appendLength(draft.setEnv.count)
    for assignment in draft.setEnv {
      append(assignment.name)
      append(assignment.value)
    }
    append(draft.permitLocalCommand?.rawValue)
    append(draft.localCommand)
    append(draft.proxyCommand)
    append(draft.connectTimeout.map(String.init))
    append(draft.strictHostKeyChecking?.rawValue)
    append(draft.userKnownHostsFile)
    append(draft.logLevel?.rawValue)
  }

  private mutating func append(_ values: [String]) {
    appendLength(values.count)
    for value in values { append(value) }
  }

  private mutating func appendLength(_ value: Int) {
    var length = UInt64(value).bigEndian
    withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
  }
}
