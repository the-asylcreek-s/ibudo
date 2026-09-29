import Foundation
import IbudoCore
import Testing
@testable import IbudoCommands

@Suite("SSH profile action codec and confirmation acceptance")
struct SSHProfileActionCodecConfirmationSwiftPMTests {
  @Test("coder options round trip through draft payload and bind confirmation")
  func coderOptionsBindConfirmation() throws {
    let command = "/opt/homebrew/bin/coder --global-config \"/Users/me/Library/Application Support/coderv2\" ssh --stdio %h"
    let first = try SSHProfileEditableDraft(
      displayName: "Coder", address: "workspace.coder", proxyCommand: command,
      connectTimeout: 0, strictHostKeyChecking: .no,
      userKnownHostsFile: "/dev/null", logLevel: .error)
    let decoded = try SSHProfileActionDraftCodec.decode(SSHProfileActionDraftCodec.encode(first))
    #expect(decoded == first)
    let id = SSHProfileActionConfirmation.commandID(actionID: "ssh.create_profile", draft: first)
    let variants = try [
      SSHProfileEditableDraft(displayName: "Coder", address: "workspace.coder", proxyCommand: "coder ssh --stdio %h", connectTimeout: 0, strictHostKeyChecking: .no, userKnownHostsFile: "/dev/null", logLevel: .error),
      SSHProfileEditableDraft(displayName: "Coder", address: "workspace.coder", proxyCommand: command, connectTimeout: 1, strictHostKeyChecking: .no, userKnownHostsFile: "/dev/null", logLevel: .error),
      SSHProfileEditableDraft(displayName: "Coder", address: "workspace.coder", proxyCommand: command, connectTimeout: 0, strictHostKeyChecking: .yes, userKnownHostsFile: "/dev/null", logLevel: .error),
      SSHProfileEditableDraft(displayName: "Coder", address: "workspace.coder", proxyCommand: command, connectTimeout: 0, strictHostKeyChecking: .no, userKnownHostsFile: "/other", logLevel: .error),
      SSHProfileEditableDraft(displayName: "Coder", address: "workspace.coder", proxyCommand: command, connectTimeout: 0, strictHostKeyChecking: .no, userKnownHostsFile: "/dev/null", logLevel: .quiet),
    ]
    for variant in variants {
      #expect(SSHProfileActionConfirmation.commandID(actionID: "ssh.create_profile", draft: variant) != id)
    }
  }

  @Test("draft byte limit is enforced before JSON decoding")
  func byteLimitPrecedesJSONDecoding() {
    let oversizedMalformed = String(
      repeating: "{",
      count: SSHProfileEditingLimits.maxEncodedDraftByteCount + 1
    )
    expectCodecError(.encodedDraftTooLarge) {
      _ = try SSHProfileActionDraftCodec.decode(oversizedMalformed)
    }
  }

  @Test("malformed draft matrix has bounded diagnostics")
  func malformedDraftMatrix() throws {
    let base = try Self.baseJSONObject()
    let cases: [(SSHProfileActionDraftCodecError, Any)] = [
      (.malformed, []),
      (.malformed, ["draft": base["draft"] as Any]),
      (.unsupportedVersion, ["version": 2, "draft": base["draft"] as Any]),
      (.unknownField, ["version": 1, "draft": base["draft"] as Any, "extra": true]),
      (.malformed, ["version": 1, "draft": []]),
      (.unknownField, try Self.replacingDraft(in: base, key: "extra", value: true)),
      (.malformed, try Self.removingDraftKey(in: base, key: "display_name")),
      (.malformed, try Self.replacingDraft(in: base, key: "is_favorite", value: "false")),
      (.malformed, try Self.replacingDraft(in: base, key: "port", value: 0)),
      (.malformed, try Self.replacingDraft(in: base, key: "identities_only", value: "maybe")),
      (.malformed, try Self.replacingDraft(in: base, key: "identity_file_paths", value: [1])),
      (
        .malformed,
        try Self.replacingDraft(
          in: base,
          key: "tags",
          value: Array(repeating: "tag", count: SSHProfileLimits.maxTags + 1)
        )
      ),
      (
        .unknownField,
        try Self.replacingDraft(
          in: base,
          key: "set_env",
          value: [["name": "A", "value": "1", "extra": true]]
        )
      ),
    ]

    for (expected, object) in cases {
      let raw = try Self.json(object)
      expectCodecError(expected) {
        _ = try SSHProfileActionDraftCodec.decode(raw)
      }
    }
  }

  @Test("command confirmation covers every draft field and collection order")
  func commandConfirmationCoversEveryDraftField() throws {
    let base = try Self.draft()
    let variants = try [
      Self.draft(displayName: "Other"),
      Self.draft(address: "other.example.com"),
      Self.draft(username: "other"),
      Self.draft(port: 2200),
      Self.draft(identityFilePaths: ["/b", "/a"]),
      Self.draft(tags: ["blue", "prod"]),
      Self.draft(isFavorite: false),
      Self.draft(identitiesOnly: .no),
      Self.draft(addKeysToAgent: .ask),
      Self.draft(
        setEnv: [
          try .init(name: "SECRET_ENV_BETA", value: "secret-env-value-two"),
          try .init(name: "SECRET_ENV_ALPHA", value: "secret-env-value-one"),
        ]
      ),
      Self.draft(permitLocalCommand: .no, localCommand: nil),
      Self.draft(localCommand: "echo changed"),
    ]
    let baseID = SSHProfileActionConfirmation.commandID(
      actionID: "ssh.profile.update",
      profileID: Self.profileID,
      revision: try .init(4),
      draft: base
    )
    for variant in variants {
      #expect(
        SSHProfileActionConfirmation.commandID(
          actionID: "ssh.profile.update",
          profileID: Self.profileID,
          revision: try .init(4),
          draft: variant
        ) != baseID
      )
    }
  }

  @Test("confirmation domains and target inputs are separated")
  func confirmationDomainsAndTargetsAreSeparated() throws {
    let draft = try Self.draft()
    let revision = try SSHProfileRevision(4)
    let command = SSHProfileActionConfirmation.commandID(
      actionID: "ssh.profile.update",
      profileID: Self.profileID,
      revision: revision,
      draft: draft
    )
    let changedAction = SSHProfileActionConfirmation.commandID(
      actionID: "ssh.profile.duplicate",
      profileID: Self.profileID,
      revision: revision,
      draft: draft
    )
    let changedTarget = SSHProfileActionConfirmation.commandID(
      actionID: "ssh.profile.update",
      profileID: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
      revision: revision,
      draft: draft
    )
    let changedRevision = SSHProfileActionConfirmation.commandID(
      actionID: "ssh.profile.update",
      profileID: Self.profileID,
      revision: try .init(5),
      draft: draft
    )
    let deletion = SSHProfileActionConfirmation.deleteID(
      actionID: "ssh.profile.delete",
      profileID: Self.profileID,
      revision: revision,
      token: "token"
    )
    let changedToken = SSHProfileActionConfirmation.deleteID(
      actionID: "ssh.profile.delete",
      profileID: Self.profileID,
      revision: revision,
      token: "other-token"
    )
    let conflict = SSHProfileActionConfirmation.conflictID(
      actionID: "ssh.profile.update",
      profileID: Self.profileID,
      revision: revision,
      draft: draft
    )

    let ids = [command, changedAction, changedTarget, changedRevision, deletion, changedToken, conflict]
    let sensitiveValues = [
      "Production", "prod.example.com", "deploy", "/a", "/b", "prod", "blue",
      "SECRET_ENV_ALPHA", "secret-env-value-one", "SECRET_ENV_BETA", "secret-env-value-two",
      "echo ready", Self.profileID.uuidString.lowercased(), "token",
    ]
    #expect(Set(ids).count == ids.count)
    #expect(ids.allSatisfy { $0.hasPrefix("ssh-profile-v1-") })
    #expect(ids.allSatisfy { id in sensitiveValues.allSatisfy { !id.contains($0) } })
  }

  private static let profileID = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!

  private static func draft(
    displayName: String = "Production",
    address: String = "prod.example.com",
    username: String? = "deploy",
    port: UInt16? = 22,
    identityFilePaths: [String] = ["/a", "/b"],
    tags: [String] = ["prod", "blue"],
    isFavorite: Bool = true,
    identitiesOnly: SSHYesNo? = .yes,
    addKeysToAgent: SSHAddKeysToAgentValue? = .confirm,
    setEnv: [SSHEnvironmentAssignment]? = nil,
    permitLocalCommand: SSHYesNo? = .yes,
    localCommand: String? = "echo ready"
  ) throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: displayName,
      address: address,
      username: username,
      port: port,
      identityFilePaths: identityFilePaths,
      tags: tags,
      isFavorite: isFavorite,
      identitiesOnly: identitiesOnly,
      addKeysToAgent: addKeysToAgent,
      setEnv: try setEnv ?? [
        .init(name: "SECRET_ENV_ALPHA", value: "secret-env-value-one"),
        .init(name: "SECRET_ENV_BETA", value: "secret-env-value-two"),
      ],
      permitLocalCommand: permitLocalCommand,
      localCommand: localCommand
    )
  }

  private static func baseJSONObject() throws -> [String: Any] {
    let raw = try SSHProfileActionDraftCodec.encode(draft())
    return try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
  }

  private static func replacingDraft(
    in envelope: [String: Any],
    key: String,
    value: Any
  ) throws -> [String: Any] {
    var envelope = envelope
    var draft = try #require(envelope["draft"] as? [String: Any])
    draft[key] = value
    envelope["draft"] = draft
    return envelope
  }

  private static func removingDraftKey(
    in envelope: [String: Any],
    key: String
  ) throws -> [String: Any] {
    var envelope = envelope
    var draft = try #require(envelope["draft"] as? [String: Any])
    draft.removeValue(forKey: key)
    envelope["draft"] = draft
    return envelope
  }

  private static func json(_ object: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  private func expectCodecError(
    _ expected: SSHProfileActionDraftCodecError,
    operation: () throws -> Void
  ) {
    do {
      try operation()
      Issue.record("Expected codec failure \(expected.rawValue)")
    } catch let error as SSHProfileActionDraftCodecError {
      #expect(error.rawValue == expected.rawValue)
    } catch {
      Issue.record("Unexpected error \(error)")
    }
  }
}
