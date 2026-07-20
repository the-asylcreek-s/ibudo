import Foundation
import IbudoCommands
import IbudoCore

enum SSHProfilesPrivacySentinels {
  static let profileID = UUID(uuidString: "a17a0000-0000-4000-8000-000000000007")!
  static let eligibleInvalidID = UUID(uuidString: "b17b0000-0000-4000-8000-000000000007")!
  static let credentialID = UUID(uuidString: "c17c0000-0000-4000-8000-000000000007")!
  static let invalidRevisionID = UUID(uuidString: "d17d0000-0000-4000-8000-000000000007")!
  static let unsafeMetadataID = UUID(uuidString: "e17e0000-0000-4000-8000-000000000007")!
  static let invalidRevision: Int64 = -424_209
  static let eligibleInvalidAddress = "ssh-profiles-eligible-invalid-address-sentinel.example"
  static let invalidRevisionAddress = "ssh-profiles-invalid-revision-address-sentinel.example"
  static let unsafeMetadataAddress = "ssh-profiles-unsafe-metadata-address-sentinel.example"
  static let unsafeMetadataText = "SSH_PROFILES_UNSAFE_METADATA_RAW_SENTINEL"
  static let unsafeMetadata = Data(unsafeMetadataText.utf8)
  static let recoveryTokenText = "SSH_PROFILES_RECOVERY_TOKEN_RAW_SENTINEL"
  static let recoveryToken = Data(recoveryTokenText.utf8).base64EncodedString()
  static let invalidDeletionTokenText = "SSH_PROFILES_INVALID_DELETE_TOKEN_RAW_SENTINEL"
  static let invalidDeletionToken = Data(invalidDeletionTokenText.utf8).base64EncodedString()
  static let profile = try! SSHProfile(
    id: profileID,
    profileRevision: 424_207,
    displayName: "SSH_PROFILES_PROFILE_NAME_SENTINEL",
    address: "ssh-profiles-address-sentinel.example",
    username: "ssh_profiles_username_sentinel",
    port: 60_207,
    authenticationMode: .identityFile,
    identityFileReferences: [
      SSHIdentityFileReference(path: "/ssh-profiles/identity/path/sentinel")
    ],
    supportedOptions: SSHProfileOptions(
      identitiesOnly: .yes,
      addKeysToAgent: .confirm,
      setEnv: [
        SSHEnvironmentAssignment(name: "SSH_PROFILES_ENV_NAME", value: "SSH_PROFILES_ENV_VALUE")
      ],
      permitLocalCommand: .yes,
      localCommand: "printf SSH_PROFILES_PROFILE_COMMAND_SENTINEL"
    ),
    credentialLinks: [
      SSHProfileCredentialLink(
        purpose: .loginPassword, credentialID: SSHCredentialID(credentialID))
    ],
    tags: ["SSH_PROFILES_PROFILE_TAG_SENTINEL"],
    isFavorite: true,
    sourceProvenance: SSHProfileSourceProvenance(
      sourceID: "/ssh-profiles/source/path/sentinel",
      hostSelector: "SSH_PROFILES_SOURCE_ALIAS_SENTINEL",
      declaration: SSHSourceSpan(
        sourceID: "/ssh-profiles/source/path/sentinel",
        startLine: 420_207,
        endLine: 420_208
      ),
      contributingSpans: [
        SSHSourceSpan(
          sourceID: "/ssh-profiles/contributing/source/sentinel",
          startLine: 420_209,
          endLine: 420_210
        )
      ],
      importerVersion: 420_211
    ),
    createdAt: Date(timeIntervalSince1970: 1_872_070_001),
    updatedAt: Date(timeIntervalSince1970: 1_872_070_002),
    lastSuccessfulConnectionAt: Date(timeIntervalSince1970: 1_872_070_003),
    lastLaunchAttemptAt: Date(timeIntervalSince1970: 1_872_070_004)
  )
  static let unlinkedProfile = try! SSHProfile(
    id: profile.id,
    profileRevision: profile.profileRevision - 1,
    displayName: profile.displayName,
    address: profile.address,
    username: profile.username,
    port: profile.port,
    authenticationMode: profile.authenticationMode,
    identityFileReferences: profile.identityFileReferences,
    supportedOptions: profile.supportedOptions,
    tags: profile.tags,
    isFavorite: profile.isFavorite,
    sourceProvenance: profile.sourceProvenance,
    createdAt: profile.createdAt,
    updatedAt: Date(timeIntervalSince1970: profile.updatedAt.timeIntervalSince1970 - 1),
    lastSuccessfulConnectionAt: profile.lastSuccessfulConnectionAt,
    lastLaunchAttemptAt: profile.lastLaunchAttemptAt
  )
  static let draft = try! SSHProfileEditableDraft(
    displayName: "SSH_PROFILES_DRAFT_NAME_SENTINEL",
    address: "ssh-profiles-draft-address-sentinel.example",
    username: "ssh_profiles_draft_username_sentinel",
    port: 60_208,
    identityFilePaths: ["/ssh-profiles/draft/identity/sentinel"],
    tags: ["SSH_PROFILES_DRAFT_TAG_SENTINEL"],
    isFavorite: true,
    identitiesOnly: .no,
    addKeysToAgent: .ask,
    setEnv: [
      SSHEnvironmentAssignment(name: "SSH_PROFILES_DRAFT_ENV", value: "SSH_PROFILES_DRAFT_VALUE")
    ],
    permitLocalCommand: .yes,
    localCommand: "printf SSH_PROFILES_DRAFT_COMMAND_SENTINEL"
  )
  static let encodedDraft = try! SSHProfileActionDraftPayload.encode(draft)
  static let encodedProfile = String(
    data: try! JSONEncoder().encode(profile),
    encoding: .utf8
  )!
  static let values: [String] =
    [
      profileID.uuidString,
      eligibleInvalidID.uuidString,
      credentialID.uuidString,
      invalidRevisionID.uuidString,
      unsafeMetadataID.uuidString,
      "424207",
      String(invalidRevision),
      eligibleInvalidAddress,
      invalidRevisionAddress,
      unsafeMetadataAddress,
      unsafeMetadataText,
      unsafeMetadata.base64EncodedString(),
      unsafeMetadata.map { String(format: "%02x", $0) }.joined(),
      profile.displayName,
      profile.address,
      profile.username!,
      String(profile.port!),
      profile.identityFileReferences[0].path,
      profile.supportedOptions.setEnv[0].name,
      profile.supportedOptions.setEnv[0].value,
      profile.supportedOptions.localCommand!,
      profile.tags[0],
      profile.sourceProvenance!.sourceID,
      profile.sourceProvenance!.hostSelector,
      String(profile.sourceProvenance!.declaration.startLine),
      String(profile.sourceProvenance!.declaration.endLine),
      profile.sourceProvenance!.contributingSpans[0].sourceID,
      String(profile.sourceProvenance!.contributingSpans[0].startLine),
      String(profile.sourceProvenance!.contributingSpans[0].endLine),
      String(profile.sourceProvenance!.importerVersion),
      draft.displayName,
      draft.address,
      draft.username!,
      String(draft.port!),
      draft.identityFilePaths[0],
      draft.tags[0],
      draft.setEnv[0].name,
      draft.setEnv[0].value,
      draft.localCommand!,
      encodedDraft,
      encodedProfile,
      recoveryTokenText,
      recoveryToken,
      invalidDeletionTokenText,
      invalidDeletionToken,
    ] + timestampRepresentations

  private static let timestampRepresentations = [
    profile.createdAt,
    profile.updatedAt,
    profile.lastSuccessfulConnectionAt!,
    profile.lastLaunchAttemptAt!,
  ].flatMap { date in
    let epoch = date.timeIntervalSince1970
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let encoded = try! JSONEncoder().encode(date)
    return [
      String(Int64(epoch)),
      String(format: "%.1f", epoch),
      String(describing: date),
      iso.string(from: date),
      String(data: encoded, encoding: .utf8)!,
    ]
  }
}
