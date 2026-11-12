import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

@MainActor
@Suite("SSHProfileActionSwiftPMTests")
struct SSHProfileActionSwiftPMTests {
  private let profileID = UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!

  @Test
  func privateSHA256MatchesEmptyAndStandardMultiBlockVectors() {
    #expect(
      Self.hex(SSHProfileSHA256.hash(Data()))
        == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    )
    let multiBlock = Data(
      "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8
    )
    #expect(
      Self.hex(SSHProfileSHA256.hash(multiBlock))
        == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
    )
  }

  @Test
  func descriptorsRegisterExactSchemasAndRegistryRejectsScalarContractViolations() throws {
    let registry = try ActionRegistry.builtIns()
    let contracts: [(ActionID, [String: (ActionPayloadValueType, Bool)])] = [
      ("ssh.open_create_profile_modal", [:]),
      ("ssh.create_profile", ["draft": (.string, true)]),
      ("ssh.edit_profile", ["profile_id": (.string, true)]),
      (
        "ssh.update_profile",
        [
          "profile_id": (.string, true),
          "expected_revision": (.string, true),
          "draft": (.string, true),
        ]
      ),
      (
        "ssh.recover_profile",
        [
          "profile_id": (.string, true),
          "recovery_token": (.string, true),
          "draft": (.string, true),
        ]
      ),
      (
        "ssh.duplicate_profile",
        ["profile_id": (.string, true), "expected_revision": (.string, true)]
      ),
      (
        "ssh.delete_profile",
        [
          "profile_id": (.string, true),
          "expected_revision": (.string, false),
          "invalid_row_token": (.string, false),
        ]
      ),
      (
        "ssh.set_profile_favorite",
        [
          "profile_id": (.string, true),
          "expected_revision": (.string, true),
          "is_favorite": (.bool, true),
        ]
      ),
    ]

    for (actionID, fields) in contracts {
      let descriptor = try #require(registry.descriptor(for: actionID))
      #expect(descriptor.category == .ssh)
      #expect(descriptor.context == .workspace)
      #expect(descriptor.recordsActivity)
      #expect(!descriptor.requiresConfirmation)
      #expect(Set(descriptor.payloadSchema.fields.keys) == Set(fields.keys))
      for (key, contract) in fields {
        #expect(descriptor.payloadSchema.fields[key]?.valueType == contract.0)
        #expect(descriptor.payloadSchema.fields[key]?.isRequired == contract.1)
      }
    }

    Self.expectInvalid(
      registry.validate(ActionRequest(id: "ssh.create_profile")),
      .missingRequiredPayload(actionID: "ssh.create_profile", key: "draft")
    )
    Self.expectInvalid(
      registry.validate(
        ActionRequest(id: "ssh.create_profile", payload: ["draft": .bool(true)])),
      .wrongPayloadType(actionID: "ssh.create_profile", key: "draft", expected: .string)
    )
    Self.expectInvalid(
      registry.validate(
        ActionRequest(
          id: "ssh.edit_profile",
          payload: ["profile_id": .string(profileID.uuidString), "extra": .string("secret")]
        )),
      .unknownPayloadKey(actionID: "ssh.edit_profile", key: "extra")
    )
  }

  @Test
  func draftCodecIsVersionedStrictBoundedAndRevalidatesCollections() async throws {
    let recorder = try SSHProfileActionRecorder(profile: Self.profile(id: profileID, revision: 1))
    let dispatcher = try Self.dispatcher(recorder)
    let validDraft = try Self.draft()
    let encoded = try SSHProfileActionDraftPayload.encode(validDraft)
    let object = try #require(
      JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any]
    )
    #expect(Set(object.keys) == ["version", "draft"])
    #expect((object["version"] as? NSNumber)?.intValue == 1)
    let wireDraft = try #require(object["draft"] as? [String: Any])
    #expect(
      Set(wireDraft.keys) == [
        "display_name", "address", "username", "port", "identity_file_paths", "tags",
        "is_favorite", "identities_only", "add_keys_to_agent", "set_env",
        "permit_local_command", "local_command", "proxy_command", "connect_timeout",
        "strict_host_key_checking", "user_known_hosts_file", "log_level",
      ]
    )

    let invalidDrafts = [
      String(repeating: "{", count: SSHProfileEditingLimits.maxEncodedDraftByteCount + 1),
      try Self.json(version: 2),
      try Self.json(envelopeExtra: "unique-envelope-sentinel"),
      try Self.json(draftExtra: "unique-draft-sentinel"),
      try Self.json(setEnvExtra: "unique-env-sentinel"),
      try Self.json(tags: Array(repeating: "tag", count: SSHProfileLimits.maxTags + 1)),
    ]
    for raw in invalidDrafts {
      let result = try await dispatcher.dispatchAsync(
        ActionRequest(id: "ssh.create_profile", payload: ["draft": .string(raw)]),
        context: ActionContextSnapshot()
      )
      guard case .failed(let failure) = result else {
        Issue.record("Expected bounded draft failure")
        continue
      }
      #expect(failure.message.count < 128)
      #expect(!failure.message.contains("sentinel"))
    }
    #expect(recorder.createdDrafts.isEmpty)
  }

  @Test
  func canonicalRevisionAcceptsInt64MaxAndRejectsEveryNoncanonicalShape() async throws {
    let maxRevision = UInt64(Int64.max)
    let current = try Self.profile(id: profileID, revision: maxRevision)
    let recorder = try SSHProfileActionRecorder(profile: current)
    recorder.updateOutcome = .unavailable
    let dispatcher = try Self.dispatcher(recorder)
    let draft = try SSHProfileActionDraftPayload.encode(Self.draft())

    _ = try await dispatcher.dispatchAsync(
      Self.request(
        "ssh.update_profile",
        profileID: profileID,
        revision: String(Int64.max),
        draft: draft
      ),
      context: ActionContextSnapshot()
    )
    #expect(recorder.updatedRevisions == [try SSHProfileRevision(maxRevision)])

    for raw in ["", "0", "01", "+1", "-1", " 1", "1 ", "1.0", "9223372036854775808"] {
      let before = recorder.updatedRevisions.count
      let result = try await dispatcher.dispatchAsync(
        Self.request("ssh.update_profile", profileID: profileID, revision: raw, draft: draft),
        context: ActionContextSnapshot()
      )
      #expect(result.failureCode == "ssh_invalid_revision")
      #expect(recorder.updatedRevisions.count == before)
    }
  }

  @Test
  func openCreateAndEditPresentTypedCurrentStateWithoutMutation() async throws {
    let profile = try Self.profile(id: profileID, revision: 7)
    let recorder = try SSHProfileActionRecorder(profile: profile)
    let dispatcher = try Self.dispatcher(recorder)

    #expect(
      try await dispatcher.dispatchAsync(
        ActionRequest(id: "ssh.open_create_profile_modal"),
        context: ActionContextSnapshot()
      ).isSucceeded
    )
    #expect(
      try await dispatcher.dispatchAsync(
        ActionRequest(
          id: "ssh.edit_profile",
          payload: ["profile_id": .string(profileID.uuidString)]
        ),
        context: ActionContextSnapshot()
      ).isSucceeded
    )
    #expect(recorder.presentations.count == 2)
    #expect(recorder.presentations.first == .create)
    guard case .edit(let presentedID, let revision, let draft) = recorder.presentations.last else {
      Issue.record("Expected valid edit presentation")
      return
    }
    let expectedRevision = try SSHProfileRevision(7)
    #expect(presentedID == profileID)
    #expect(revision == expectedRevision)
    #expect(draft.displayName == profile.displayName)
    #expect(recorder.totalMutationCount == 0)
  }

  @Test
  func editPresentsRecoveryOrDeleteReimportOnlyFromInjectedCurrentReads() async throws {
    let invalid = try SSHProfileInvalidResult(profileID: profileID, reasonCodes: [.emptyAddress])
    let recorder = try SSHProfileActionRecorder(profile: nil)
    recorder.readResult = .invalid(invalid)
    let recoveryIntent = SSHProfileRecoveryEditorIntent(
      profileID: profileID,
      token: try SSHProfileRecoveryToken(encodedValue: "AQID"),
      values: try SSHProfileRecoveryEditorValues(displayName: "Host", address: " ")
    )
    recorder.recoveryReadOutcome = .available(recoveryIntent)
    let dispatcher = try Self.dispatcher(recorder)
    let request = ActionRequest(
      id: "ssh.edit_profile",
      payload: ["profile_id": .string(profileID.uuidString)]
    )

    #expect(
      try await dispatcher.dispatchAsync(request, context: ActionContextSnapshot()).isSucceeded)
    #expect(recorder.presentations == [.recovery(recoveryIntent)])

    recorder.presentations.removeAll()
    recorder.recoveryReadOutcome = .unavailable
    recorder.invalidTokenOutcome = .succeeded(
      SSHInvalidProfileDeletionIntent(
        profileID: profileID,
        token: try SSHInvalidProfileDeletionToken(encodedValue: "BAUG")
      ))
    #expect(
      try await dispatcher.dispatchAsync(request, context: ActionContextSnapshot()).isSucceeded)
    #expect(
      recorder.presentations == [
        .deleteOrReimport(
          profileID: profileID,
          invalidRowToken: try SSHInvalidProfileDeletionToken(encodedValue: "BAUG")
        )
      ]
    )
    #expect(recorder.totalMutationCount == 0)
  }

  @Test
  func createCommandRequiresExactDynamicConfirmationBeforeMutation() async throws {
    let sentinelCommand = "unique-command-sentinel"
    let recorder = try SSHProfileActionRecorder(profile: nil)
    let dispatcher = try Self.dispatcher(recorder)
    let draft = try SSHProfileActionDraftPayload.encode(
      Self.draft(permitLocalCommand: .yes, localCommand: sentinelCommand)
    )
    let request = ActionRequest(id: "ssh.create_profile", payload: ["draft": .string(draft)])

    let first = try await dispatcher.dispatchAsync(request, context: ActionContextSnapshot())
    guard case .requiresConfirmation(let prompt) = first else {
      Issue.record("Expected command confirmation")
      return
    }
    #expect(!prompt.id.contains(sentinelCommand))
    #expect(!prompt.message.contains(sentinelCommand))
    #expect(recorder.createdDrafts.isEmpty)

    let mismatch = try await dispatcher.dispatchAsync(
      request,
      context: ActionContextSnapshot(),
      confirmation: .confirmed("wrong-confirmation")
    )
    #expect(mismatch.failureCode == "ssh_invalid_profile_confirmation")
    #expect(recorder.createdDrafts.isEmpty)

    let confirmed = try await dispatcher.dispatchAsync(
      request,
      context: ActionContextSnapshot(),
      confirmation: .confirmed(prompt.id)
    )
    #expect(confirmed.isSucceeded)
    #expect(recorder.createdDrafts.count == 1)
    #expect(recorder.refreshCount == 1)
  }

  @Test
  func directCurrentStateStaleUpdateWaitsForExactConflictAcknowledgementWithoutMutation()
    async throws
  {
    let recorder = try SSHProfileActionRecorder(profile: Self.profile(id: profileID, revision: 8))
    let dispatcher = try Self.dispatcher(recorder)
    let request = Self.request(
      "ssh.update_profile",
      profileID: profileID,
      revision: "7",
      draft: try SSHProfileActionDraftPayload.encode(Self.draft())
    )

    let first = try await dispatcher.dispatchAsync(request, context: ActionContextSnapshot())
    guard case .requiresConfirmation(let conflict) = first else {
      Issue.record("Expected conflict acknowledgement")
      return
    }
    #expect(recorder.updatedRevisions.isEmpty)
    #expect(recorder.refreshCount == 0)

    #expect(
      try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot(),
        confirmation: .confirmed("wrong-conflict")
      ).failureCode == "ssh_invalid_profile_confirmation"
    )
    #expect(recorder.refreshCount == 0)

    #expect(
      try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot(),
        confirmation: .confirmed(conflict.id)
      ).isSucceeded
    )
    #expect(recorder.refreshCount == 1)
    #expect(recorder.updatedRevisions.isEmpty)
  }

  @Test
  func updateConfirmsOnlyIntroducedOrChangedExecutableCommand() async throws {
    let current = try Self.profile(
      id: profileID,
      revision: 6,
      permitLocalCommand: .yes,
      localCommand: "already-confirmed-command"
    )
    let recorder = try SSHProfileActionRecorder(profile: current)
    let dispatcher = try Self.dispatcher(recorder)
    let unchanged = Self.request(
      "ssh.update_profile",
      profileID: profileID,
      revision: "6",
      draft: try SSHProfileActionDraftPayload.encode(
        Self.draft(permitLocalCommand: .yes, localCommand: "already-confirmed-command")
      )
    )

    #expect(
      try await dispatcher.dispatchAsync(unchanged, context: ActionContextSnapshot()).isSucceeded)
    #expect(recorder.updatedRevisions == [try SSHProfileRevision(6)])

    let changed = Self.request(
      "ssh.update_profile",
      profileID: profileID,
      revision: "6",
      draft: try SSHProfileActionDraftPayload.encode(
        Self.draft(permitLocalCommand: .yes, localCommand: "changed-command-sentinel")
      )
    )
    guard
      case .requiresConfirmation(let prompt) = try await dispatcher.dispatchAsync(
        changed,
        context: ActionContextSnapshot()
      )
    else {
      Issue.record("Expected changed command confirmation")
      return
    }
    #expect(!prompt.id.contains("sentinel"))
    #expect(!prompt.message.contains("sentinel"))
    #expect(recorder.updatedRevisions.count == 1)
  }

  @Test
  func missingUpdateRefreshesImmediatelyWithoutMutationOrInventedState() async throws {
    let recorder = try SSHProfileActionRecorder(profile: nil)
    let dispatcher = try Self.dispatcher(recorder)
    let request = Self.request(
      "ssh.update_profile",
      profileID: profileID,
      revision: "1",
      draft: try SSHProfileActionDraftPayload.encode(Self.draft())
    )

    #expect(
      try await dispatcher.dispatchAsync(request, context: ActionContextSnapshot()).failureCode
        == "ssh_profile_missing"
    )
    #expect(recorder.updatedRevisions.isEmpty)
    #expect(recorder.refreshCount == 1)
  }

  @Test
  func transactionalDuplicateConflictUsesSecondPromptAndNeverRetriesMutation() async throws {
    let source = try Self.profile(
      id: profileID,
      revision: 4,
      permitLocalCommand: .yes,
      localCommand: "unique-duplicate-command"
    )
    let recorder = try SSHProfileActionRecorder(profile: source)
    recorder.duplicateOutcome = .stale
    let dispatcher = try Self.dispatcher(recorder)
    let request = Self.request("ssh.duplicate_profile", profileID: profileID, revision: "4")

    guard
      case .requiresConfirmation(let commandPrompt) = try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot()
      )
    else {
      Issue.record("Expected command confirmation")
      return
    }
    #expect(recorder.duplicatedRevisions.isEmpty)

    guard
      case .requiresConfirmation(let conflictPrompt) = try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot(),
        confirmation: .confirmed(commandPrompt.id)
      )
    else {
      Issue.record("Expected second conflict acknowledgement")
      return
    }
    #expect(conflictPrompt.id != commandPrompt.id)
    #expect(recorder.duplicatedRevisions.count == 1)
    #expect(recorder.refreshCount == 0)

    #expect(
      try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot(),
        confirmation: .confirmed(conflictPrompt.id)
      ).isSucceeded
    )
    #expect(recorder.duplicatedRevisions.count == 1)
    #expect(recorder.refreshCount == 1)
  }

  @Test
  func duplicateConflictAcknowledgementBindsExactResolvedSourceDraft() async throws {
    func conflictID(command: String) async throws -> String {
      let recorder = try SSHProfileActionRecorder(
        profile: Self.profile(
          id: profileID,
          revision: 4,
          permitLocalCommand: .yes,
          localCommand: command
        )
      )
      recorder.duplicateOutcome = .stale
      let dispatcher = try Self.dispatcher(recorder)
      let request = Self.request("ssh.duplicate_profile", profileID: profileID, revision: "4")
      guard
        case .requiresConfirmation(let commandPrompt) = try await dispatcher.dispatchAsync(
          request,
          context: ActionContextSnapshot()
        )
      else {
        throw TestError.missingPrompt
      }
      guard
        case .requiresConfirmation(let conflictPrompt) = try await dispatcher.dispatchAsync(
          request,
          context: ActionContextSnapshot(),
          confirmation: .confirmed(commandPrompt.id)
        )
      else {
        throw TestError.missingPrompt
      }
      return conflictPrompt.id
    }

    let first = try await conflictID(command: "source-command-a")
    let second = try await conflictID(command: "source-command-b")
    #expect(first != second)
  }

  @Test
  func favoriteStaleAndMissingMutationRefreshImmediatelyWithoutRetry() async throws {
    let recorder = try SSHProfileActionRecorder(profile: Self.profile(id: profileID, revision: 3))
    let dispatcher = try Self.dispatcher(recorder)
    let staleRequest = Self.favoriteRequest(profileID: profileID, revision: "2")

    #expect(
      try await dispatcher.dispatchAsync(staleRequest, context: ActionContextSnapshot()).failureCode
        == "ssh_profile_conflict"
    )
    #expect(recorder.favoriteRevisions.isEmpty)
    #expect(recorder.refreshCount == 1)

    recorder.favoriteOutcome = .missing
    let currentRequest = Self.favoriteRequest(profileID: profileID, revision: "3")
    #expect(
      try await dispatcher.dispatchAsync(currentRequest, context: ActionContextSnapshot())
        .failureCode
        == "ssh_profile_missing"
    )
    #expect(recorder.favoriteRevisions.count == 1)
    #expect(recorder.refreshCount == 2)
  }

  @Test
  func deleteEnforcesXorAndExactTargetBoundConfirmationForValidAndInvalidRows() async throws {
    let recorder = try SSHProfileActionRecorder(profile: Self.profile(id: profileID, revision: 5))
    let dispatcher = try Self.dispatcher(recorder)
    let malformed = ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(profileID.uuidString),
        "expected_revision": .string("5"),
        "invalid_row_token": .string("AQID"),
      ]
    )
    #expect(
      try await dispatcher.dispatchAsync(malformed, context: ActionContextSnapshot()).failureCode
        == "ssh_invalid_delete_target"
    )
    #expect(recorder.deletedValidRevisions.isEmpty)

    let request = Self.request("ssh.delete_profile", profileID: profileID, revision: "5")
    guard
      case .requiresConfirmation(let prompt) = try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot()
      )
    else {
      Issue.record("Expected delete confirmation")
      return
    }
    #expect(recorder.deletedValidRevisions.isEmpty)
    #expect(
      try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot(),
        confirmation: .confirmed(prompt.id)
      ).isSucceeded
    )
    #expect(recorder.deletedValidRevisions == [try SSHProfileRevision(5)])
    #expect(recorder.refreshCount == 1)
  }

  @Test
  func invalidDeleteReResolvesOpaqueTokenAndAcknowledgesConflictWithoutRetry() async throws {
    let invalid = try SSHProfileInvalidResult(profileID: profileID, reasonCodes: [.invalidRevision])
    let currentToken = try SSHInvalidProfileDeletionToken(encodedValue: "AQID")
    let staleToken = try SSHInvalidProfileDeletionToken(encodedValue: "BAUG")
    let recorder = try SSHProfileActionRecorder(profile: nil)
    recorder.readResult = .invalid(invalid)
    recorder.invalidTokenOutcome = .succeeded(
      SSHInvalidProfileDeletionIntent(profileID: profileID, token: currentToken)
    )
    let dispatcher = try Self.dispatcher(recorder)
    let request = ActionRequest(
      id: "ssh.delete_profile",
      payload: [
        "profile_id": .string(profileID.uuidString),
        "invalid_row_token": .string(staleToken.encodedValue),
      ]
    )

    guard
      case .requiresConfirmation(let deletePrompt) = try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot()
      )
    else {
      Issue.record("Expected invalid-row delete confirmation")
      return
    }
    guard
      case .requiresConfirmation(let conflictPrompt) = try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot(),
        confirmation: .confirmed(deletePrompt.id)
      )
    else {
      Issue.record("Expected stale invalid-row conflict")
      return
    }
    #expect(recorder.deletedInvalidTokens.isEmpty)
    #expect(recorder.refreshCount == 0)
    #expect(!deletePrompt.id.contains(staleToken.encodedValue))
    #expect(!conflictPrompt.message.contains(staleToken.encodedValue))

    #expect(
      try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot(),
        confirmation: .confirmed(conflictPrompt.id)
      ).isSucceeded
    )
    #expect(recorder.deletedInvalidTokens.isEmpty)
    #expect(recorder.refreshCount == 1)
  }

  @Test
  func recoveryReResolvesTokenAndRequiresFreshCommandConfirmation() async throws {
    let invalid = try SSHProfileInvalidResult(profileID: profileID, reasonCodes: [.emptyAddress])
    let token = try SSHProfileRecoveryToken(encodedValue: "AQID")
    let recorder = try SSHProfileActionRecorder(profile: nil)
    recorder.readResult = .invalid(invalid)
    recorder.recoveryReadOutcome = .available(
      SSHProfileRecoveryEditorIntent(
        profileID: profileID,
        token: token,
        values: try SSHProfileRecoveryEditorValues(displayName: "Host", address: " ")
      )
    )
    let dispatcher = try Self.dispatcher(recorder)
    let request = ActionRequest(
      id: "ssh.recover_profile",
      payload: [
        "profile_id": .string(profileID.uuidString),
        "recovery_token": .string(token.encodedValue),
        "draft": .string(
          try SSHProfileActionDraftPayload.encode(
            Self.draft(permitLocalCommand: .yes, localCommand: "unique-recovery-command")
          )
        ),
      ]
    )

    guard
      case .requiresConfirmation(let prompt) = try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot()
      )
    else {
      Issue.record("Expected recovery confirmation")
      return
    }
    #expect(recorder.recoveredTokens.isEmpty)
    #expect(
      try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot(),
        confirmation: .confirmed(prompt.id)
      ).isSucceeded
    )
    #expect(recorder.recoveredTokens == [token])
    #expect(recorder.refreshCount == 1)
  }

  @Test
  func staleRecoveryTokenPreservesDraftUntilExactConflictAcknowledgement() async throws {
    let invalid = try SSHProfileInvalidResult(profileID: profileID, reasonCodes: [.emptyAddress])
    let currentToken = try SSHProfileRecoveryToken(encodedValue: "AQID")
    let requestedToken = try SSHProfileRecoveryToken(encodedValue: "BAUG")
    let recorder = try SSHProfileActionRecorder(profile: nil)
    recorder.readResult = .invalid(invalid)
    recorder.recoveryReadOutcome = .available(
      SSHProfileRecoveryEditorIntent(
        profileID: profileID,
        token: currentToken,
        values: try SSHProfileRecoveryEditorValues(displayName: "Host", address: " ")
      )
    )
    let dispatcher = try Self.dispatcher(recorder)
    let request = ActionRequest(
      id: "ssh.recover_profile",
      payload: [
        "profile_id": .string(profileID.uuidString),
        "recovery_token": .string(requestedToken.encodedValue),
        "draft": .string(try SSHProfileActionDraftPayload.encode(Self.draft())),
      ]
    )

    guard
      case .requiresConfirmation(let conflict) = try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot()
      )
    else {
      Issue.record("Expected recovery conflict acknowledgement")
      return
    }
    #expect(recorder.recoveredTokens.isEmpty)
    #expect(recorder.refreshCount == 0)
    #expect(!conflict.id.contains(requestedToken.encodedValue))

    #expect(
      try await dispatcher.dispatchAsync(
        request,
        context: ActionContextSnapshot(),
        confirmation: .confirmed(conflict.id)
      ).isSucceeded
    )
    #expect(recorder.recoveredTokens.isEmpty)
    #expect(recorder.refreshCount == 1)
  }
}

extension SSHProfileActionSwiftPMTests {
  static func dispatcher(_ recorder: SSHProfileActionRecorder) throws -> ActionDispatcher {
    let profileActions = SSHProfileActionHandlers(
      readProfile: recorder.readProfile,
      readRecoveryIntent: recorder.readRecoveryIntent,
      readInvalidDeletionToken: recorder.readInvalidDeletionToken,
      createProfile: recorder.createProfile,
      updateProfile: recorder.updateProfile,
      recoverProfile: recorder.recoverProfile,
      duplicateProfile: recorder.duplicateProfile,
      deleteProfile: recorder.deleteProfile,
      deleteInvalidProfile: recorder.deleteInvalidProfile,
      setFavorite: recorder.setFavorite,
      refresh: recorder.refresh,
      present: recorder.present
    )
    return ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        sshActions: SSHActionHandlers(
          profileActions: profileActions
        )
      )
    )
  }

  fileprivate static func draft(
    permitLocalCommand: SSHYesNo? = nil,
    localCommand: String? = nil
  ) throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      port: 2222,
      identityFilePaths: ["~/.ssh/id_ed25519"],
      tags: ["critical", "europe"],
      isFavorite: true,
      identitiesOnly: .yes,
      addKeysToAgent: .confirm,
      setEnv: [try SSHEnvironmentAssignment(name: "REGION", value: "west")],
      permitLocalCommand: permitLocalCommand,
      localCommand: localCommand
    )
  }

  static func profile(
    id: UUID,
    revision: UInt64,
    permitLocalCommand: SSHYesNo? = nil,
    localCommand: String? = nil
  ) throws -> SSHProfile {
    try draft(permitLocalCommand: permitLocalCommand, localCommand: localCommand).makeProfile(
      id: id,
      profileRevision: revision,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }

  fileprivate static func request(
    _ actionID: ActionID,
    profileID: UUID,
    revision: String,
    draft: String? = nil
  ) -> ActionRequest {
    var payload: [String: ActionPayload] = [
      "profile_id": .string(profileID.uuidString),
      "expected_revision": .string(revision),
    ]
    if let draft { payload["draft"] = .string(draft) }
    return ActionRequest(id: actionID, payload: payload)
  }

  fileprivate static func favoriteRequest(profileID: UUID, revision: String) -> ActionRequest {
    ActionRequest(
      id: "ssh.set_profile_favorite",
      payload: [
        "profile_id": .string(profileID.uuidString),
        "expected_revision": .string(revision),
        "is_favorite": .bool(false),
      ]
    )
  }

  fileprivate static func json(
    version: Int = 1,
    envelopeExtra: String? = nil,
    draftExtra: String? = nil,
    setEnvExtra: String? = nil,
    tags: [String] = []
  ) throws -> String {
    var assignment: [String: Any] = ["name": "REGION", "value": "west"]
    if let setEnvExtra { assignment["unknown"] = setEnvExtra }
    var draft: [String: Any] = [
      "display_name": "Production",
      "address": "prod.example.com",
      "identity_file_paths": [],
      "tags": tags,
      "is_favorite": false,
      "set_env": [assignment],
    ]
    if let draftExtra { draft["unknown"] = draftExtra }
    var envelope: [String: Any] = ["version": version, "draft": draft]
    if let envelopeExtra { envelope["unknown"] = envelopeExtra }
    let data = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
    return String(decoding: data, as: UTF8.self)
  }

  fileprivate static func expectInvalid(
    _ result: ActionRequestValidationResult,
    _ expected: ActionRequestValidationFailure
  ) {
    guard case .invalid(let failure) = result else {
      Issue.record("Expected invalid request")
      return
    }
    #expect(failure == expected)
  }

  fileprivate static func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }
}

final class SSHProfileActionRecorder: @unchecked Sendable {
  private let lock = NSLock()
  var readResult: SSHProfileReadResult?
  var recoveryReadOutcome: SSHProfileRecoveryReadOutcome = .unavailable
  var invalidTokenOutcome: SSHProfileMutationOutcome<SSHInvalidProfileDeletionIntent> = .unavailable
  var createOutcome: SSHProfileMutationOutcome<SSHProfile>
  var updateOutcome: SSHProfileMutationOutcome<SSHProfile>
  var recoverOutcome: SSHProfileMutationOutcome<SSHProfile>
  var duplicateOutcome: SSHProfileMutationOutcome<SSHProfile>
  var deleteOutcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> = .succeeded(
    .init())
  var deleteInvalidOutcome: SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> =
    .succeeded(.init())
  var favoriteOutcome: SSHProfileMutationOutcome<SSHProfile>
  var presentations: [SSHProfileActionPresentationRequest] = []
  private(set) var createdDrafts: [SSHProfileEditableDraft] = []
  private(set) var updatedRevisions: [SSHProfileRevision] = []
  private(set) var recoveredTokens: [SSHProfileRecoveryToken] = []
  private(set) var duplicatedRevisions: [SSHProfileRevision] = []
  private(set) var deletedValidRevisions: [SSHProfileRevision] = []
  private(set) var deletedInvalidTokens: [SSHInvalidProfileDeletionToken] = []
  private(set) var favoriteRevisions: [SSHProfileRevision] = []
  private(set) var refreshCount = 0

  init(profile: SSHProfile?) throws {
    readResult = profile.map(SSHProfileReadResult.valid)
    let fallback =
      try profile
      ?? SSHProfile(
        displayName: "Fallback",
        address: "fallback.example.com",
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 1)
      )
    createOutcome = .succeeded(fallback)
    updateOutcome = .succeeded(fallback)
    recoverOutcome = .succeeded(fallback)
    duplicateOutcome = .succeeded(fallback)
    favoriteOutcome = .succeeded(fallback)
  }

  var totalMutationCount: Int {
    createdDrafts.count + updatedRevisions.count + recoveredTokens.count
      + duplicatedRevisions.count + deletedValidRevisions.count
      + deletedInvalidTokens.count + favoriteRevisions.count
  }

  func readProfile(_ id: UUID) throws -> SSHProfileReadResult? { lock.withLock { readResult } }
  func readRecoveryIntent(_ id: UUID) throws -> SSHProfileRecoveryReadOutcome {
    lock.withLock { recoveryReadOutcome }
  }
  func readInvalidDeletionToken(
    _ id: UUID
  ) throws -> SSHProfileMutationOutcome<SSHInvalidProfileDeletionIntent> {
    lock.withLock { invalidTokenOutcome }
  }
  func createProfile(_ draft: SSHProfileEditableDraft) throws -> SSHProfileMutationOutcome<
    SSHProfile
  > {
    lock.withLock {
      createdDrafts.append(draft)
      return createOutcome
    }
  }
  func updateProfile(
    _ id: UUID,
    _ revision: SSHProfileRevision,
    _ draft: SSHProfileEditableDraft
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock {
      updatedRevisions.append(revision)
      return updateOutcome
    }
  }
  func recoverProfile(
    _ id: UUID,
    _ token: SSHProfileRecoveryToken,
    _ draft: SSHProfileEditableDraft
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock {
      recoveredTokens.append(token)
      return recoverOutcome
    }
  }
  func duplicateProfile(
    _ id: UUID,
    _ revision: SSHProfileRevision
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock {
      duplicatedRevisions.append(revision)
      return duplicateOutcome
    }
  }
  func deleteProfile(
    _ id: UUID,
    _ revision: SSHProfileRevision
  ) throws -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock {
      deletedValidRevisions.append(revision)
      return deleteOutcome
    }
  }
  func deleteInvalidProfile(
    _ id: UUID,
    _ token: SSHInvalidProfileDeletionToken
  ) throws -> SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement> {
    lock.withLock {
      deletedInvalidTokens.append(token)
      return deleteInvalidOutcome
    }
  }
  func setFavorite(
    _ id: UUID,
    _ revision: SSHProfileRevision,
    _ isFavorite: Bool
  ) throws -> SSHProfileMutationOutcome<SSHProfile> {
    lock.withLock {
      favoriteRevisions.append(revision)
      return favoriteOutcome
    }
  }
  func refresh() -> SSHProfileActionEffectResult {
    lock.withLock { refreshCount += 1 }
    return .succeeded
  }
  func present(_ request: SSHProfileActionPresentationRequest) -> SSHProfileActionEffectResult {
    lock.withLock { presentations.append(request) }
    return .succeeded
  }
}

extension ActionDispatchResult {
  fileprivate var isSucceeded: Bool {
    guard case .succeeded = self else { return false }
    return true
  }

  fileprivate var failureCode: String? {
    guard case .failed(let failure) = self else { return nil }
    return failure.diagnostic.diagnosticCode
  }
}

private enum TestError: Error {
  case missingPrompt
}
