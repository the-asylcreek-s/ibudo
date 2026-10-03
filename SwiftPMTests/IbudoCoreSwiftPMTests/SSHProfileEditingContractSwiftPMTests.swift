import Foundation
import IbudoCore
import Testing

@Suite("SSHProfileEditingContractSwiftPMTests")
struct SSHProfileEditingContractSwiftPMTests {
  private let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

  @Test
  func proxyCommandRequiresAcknowledgementWhenIntroducedOrChanged() throws {
    let plain = try SSHProfileEditableDraft(displayName: "Coder", address: "workspace.coder")
    let first = try SSHProfileEditableDraft(
      displayName: "Coder", address: "workspace.coder", proxyCommand: "coder ssh --stdio %h")
    let changed = try SSHProfileEditableDraft(
      displayName: "Coder", address: "workspace.coder",
      proxyCommand: "coder ssh --stdio --disable-autostart=true %h")
    let revision = try SSHProfileRevision(1)
    #expect(SSHCommandConfirmationSnapshotInput.create(draft: first).requiresAcknowledgement)
    #expect(SSHCommandConfirmationSnapshotInput.update(
      expectedRevision: revision, previous: plain, draft: first).requiresAcknowledgement)
    #expect(SSHCommandConfirmationSnapshotInput.update(
      expectedRevision: revision, previous: first, draft: changed).requiresAcknowledgement)
    #expect(!SSHCommandConfirmationSnapshotInput.update(
      expectedRevision: revision, previous: first, draft: first).requiresAcknowledgement)
  }

  @Test
  func launchAttemptRecencyIsBackwardCompatibleAndFinite() throws {
    let legacy = """
      {
        "id":"11111111-1111-1111-1111-111111111111",
        "displayName":"Host",
        "address":"host.example.com",
        "authenticationMode":"agent_or_default",
        "createdAt":0,
        "updatedAt":0
      }
      """.data(using: .utf8)!

    let decoded = try JSONDecoder().decode(SSHProfile.self, from: legacy)
    #expect(decoded.lastLaunchAttemptAt == nil)

    #expect(throws: SSHProfileValidationError.invalidTimestampOrder) {
      _ = try SSHProfile(
        displayName: "Host",
        address: "host.example.com",
        createdAt: timestamp,
        updatedAt: timestamp,
        lastLaunchAttemptAt: Date(timeIntervalSince1970: .infinity)
      )
    }
  }

  @Test(arguments: [0, 1, 2])
  func draftDerivesAuthenticationAndConstructsLaunchSnapshot(identityCount: Int) throws {
    let draft = try SSHProfileEditableDraft(
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      identityFilePaths: (0..<identityCount).map { "~/.ssh/key\($0)" },
      tags: ["critical"],
      isFavorite: true,
      identitiesOnly: .yes,
      addKeysToAgent: .confirm,
      setEnv: [try SSHEnvironmentAssignment(name: "REGION", value: "west")]
    )

    let expected: SSHAuthenticationMode =
      identityCount == 0 ? .agentOrDefault : identityCount == 1 ? .identityFile : .interactive
    #expect(draft.authenticationMode == expected)
    #expect(draft.identityFilePaths == (0..<identityCount).map { "~/.ssh/key\($0)" })

    let profile = try draft.makeProfile(createdAt: timestamp, updatedAt: timestamp)
    let snapshot = try SSHProfileLaunchSnapshot(profile: profile)
    #expect(snapshot.authenticationMode == expected)
    #expect(snapshot.identityFileReferences.map(\.path) == draft.identityFilePaths)
  }

  @Test
  func draftReusesProfileValidation() throws {
    #expect(throws: SSHProfileValidationError.emptyDisplayName) {
      _ = try SSHProfileEditableDraft(displayName: " ", address: "host")
    }
    #expect(throws: SSHProfileValidationError.invalidIdentityFilePath) {
      _ = try SSHProfileEditableDraft(
        displayName: "Host",
        address: "host",
        identityFilePaths: ["\0secret"]
      )
    }

  }

  @Test
  func commandBoundaryOwnsAStableExplicitDraftByteLimit() {
    #expect(SSHProfileEditingLimits.maxEncodedDraftByteCount == 16 * 1_024 * 1_024)
    #expect(
      SSHProfileEditingContractError.encodedDraftTooLarge.rawValue == "encoded_draft_too_large"
    )
  }

  @Test
  func commandAcknowledgementTracksOnlyExecutableTransitions() throws {
    let disabled = try Self.draft(permitLocalCommand: .no, localCommand: nil)
    let enabled = try Self.draft(permitLocalCommand: .yes, localCommand: "echo ready")
    let changed = try Self.draft(permitLocalCommand: .yes, localCommand: "echo changed")

    #expect(SSHCommandConfirmationSnapshotInput.create(draft: enabled).requiresAcknowledgement)
    #expect(!SSHCommandConfirmationSnapshotInput.create(draft: disabled).requiresAcknowledgement)
    #expect(
      !SSHCommandConfirmationSnapshotInput.update(
        expectedRevision: try SSHProfileRevision(4), previous: enabled, draft: enabled
      ).requiresAcknowledgement
    )
    #expect(
      SSHCommandConfirmationSnapshotInput.update(
        expectedRevision: try SSHProfileRevision(4), previous: disabled, draft: enabled
      ).requiresAcknowledgement
    )
    #expect(
      SSHCommandConfirmationSnapshotInput.update(
        expectedRevision: try SSHProfileRevision(4), previous: enabled, draft: changed
      ).requiresAcknowledgement
    )
    #expect(
      !SSHCommandConfirmationSnapshotInput.update(
        expectedRevision: try SSHProfileRevision(4), previous: enabled, draft: disabled
      ).requiresAcknowledgement
    )
  }

  @Test
  func duplicateAndRecoveryCanRepresentTheirStricterCommandRules() throws {
    let enabled = try Self.draft(permitLocalCommand: .yes, localCommand: "echo ready")
    let disabled = try Self.draft(permitLocalCommand: .no, localCommand: nil)
    let recoveryToken = try SSHProfileRecoveryToken(encodedValue: "AQID")

    #expect(
      SSHCommandConfirmationSnapshotInput.duplicate(
        expectedSourceRevision: try SSHProfileRevision(2), draft: enabled
      ).requiresAcknowledgement
    )
    #expect(
      SSHCommandConfirmationSnapshotInput.recovery(
        recoveryToken: recoveryToken, draft: enabled
      ).requiresAcknowledgement
    )
    #expect(
      !SSHCommandConfirmationSnapshotInput.recovery(
        recoveryToken: recoveryToken, draft: disabled
      ).requiresAcknowledgement
    )
  }

  @Test
  func opaqueTokensRejectMalformedTransportAndRemainTyped() throws {
    let recovery = try SSHProfileRecoveryToken(encodedValue: "AQID")
    let deletion = try SSHInvalidProfileDeletionToken(encodedValue: "AQID")

    #expect(recovery.encodedValue == "AQID")
    #expect(deletion.encodedValue == "AQID")
    #expect(throws: SSHProfileEditingContractError.invalidOpaqueToken) {
      _ = try SSHProfileRecoveryToken(encodedValue: "not base64")
    }
    #expect(throws: SSHProfileEditingContractError.invalidOpaqueToken) {
      _ = try SSHInvalidProfileDeletionToken(encodedValue: "")
    }
  }

  @Test
  func recoveryEditorKeepsBoundedInvalidValuesWithTypedMarkers() throws {
    let marker = try SSHProfileRecoveryFieldMarker(
      field: .address,
      disposition: .invalidValueAvailable,
      reasonCodes: [.emptyAddress]
    )
    let values = try SSHProfileRecoveryEditorValues(
      displayName: "Host",
      address: " ",
      fieldMarkers: [marker]
    )
    let profileID = UUID()
    let token = try SSHProfileRecoveryToken(encodedValue: "AQID")
    let sourceID = "/Users/example/.ssh/config"
    let provenance = try SSHProfileSourceProvenance(
      sourceID: sourceID,
      hostSelector: "host",
      declaration: try SSHSourceSpan(sourceID: sourceID, startLine: 1, endLine: 2),
      contributingSpans: [],
      importerVersion: 1
    )
    let intent = SSHProfileRecoveryEditorIntent(
      profileID: profileID,
      token: token,
      values: values,
      sourceProvenance: provenance
    )

    #expect(values.address == " ")
    #expect(values.fieldMarkers == [marker])
    #expect(intent.profileID == profileID)
    #expect(intent.token == token)
    #expect(intent.sourceProvenance == provenance)
    #expect(SSHProfileRecoveryReadOutcome.available(intent) == .available(intent))
  }

  @Test
  func recoveryEditorRedactsUnsafeScalarAndMarksItUnavailable() throws {
    let values = try SSHProfileRecoveryEditorValues(
      displayName: "Host",
      address: String(repeating: "a", count: SSHProfileLimits.maxAddressLength + 1)
    )

    #expect(values.address == nil)
    let marker = try #require(values.fieldMarkers.first { $0.field == .address })
    #expect(marker.disposition == .unavailable)
    #expect(marker.reasonCodes == [.valueTooLong])

    let unsafe = try SSHProfileRecoveryEditorValues(
      displayName: "Host",
      address: "host\u{0007}.example.com"
    )
    #expect(unsafe.address == nil)
    #expect(unsafe.fieldMarkers.first { $0.field == .address }?.disposition == .unavailable)

    let explicitlyUnavailable = try SSHProfileRecoveryEditorValues(
      displayName: "Host",
      address: "must-not-escape.example.com",
      fieldMarkers: [
        try SSHProfileRecoveryFieldMarker(
          field: .address,
          disposition: .unavailable,
          reasonCodes: [.emptyAddress]
        )
      ]
    )
    #expect(explicitlyUnavailable.address == nil)
  }

  @Test
  func recoveryFieldMarkersRequireBoundedUniqueReasons() {
    #expect(throws: SSHProfileValidationError.invalidReasonCodes) {
      _ = try SSHProfileRecoveryFieldMarker(
        field: .address,
        disposition: .invalidValueAvailable,
        reasonCodes: []
      )
    }
    #expect(throws: SSHProfileValidationError.invalidReasonCodes) {
      _ = try SSHProfileRecoveryFieldMarker(
        field: .address,
        disposition: .invalidValueAvailable,
        reasonCodes: [.emptyAddress, .emptyAddress]
      )
    }
    #expect(throws: SSHProfileValidationError.tooManyFieldReasonCodes) {
      _ = try SSHProfileRecoveryFieldMarker(
        field: .address,
        disposition: .unavailable,
        reasonCodes: Array(
          repeating: .emptyAddress,
          count: SSHProfileLimits.maxFieldReasonCodes + 1
        )
      )
    }
  }

  @Test
  func recoveryEditorRejectsReasonOverflowIntroducedBySanitization() throws {
    let maximalMarker = try SSHProfileRecoveryFieldMarker(
      field: .displayName,
      disposition: .invalidValueAvailable,
      reasonCodes: [
        .emptyDisplayName,
        .emptyAddress,
        .invalidRevision,
        .invalidIdentityFilePath,
        .invalidEnvironmentAssignment,
        .invalidLocalCommandPolicy,
        .invalidTimestampOrder,
        .invalidAuthenticationMode,
        .invalidSupportedOption,
        .invalidCredentialLink,
        .invalidUsername,
        .invalidPort,
        .invalidSourceIdentity,
        .invalidSourceSpan,
        .invalidSourceProvenance,
        .tooManyContributingSpans,
      ]
    )
    let unsafeAddress = String(
      repeating: "a",
      count: SSHProfileLimits.maxAddressLength + 1
    )

    #expect(throws: SSHProfileValidationError.tooManyFieldReasonCodes) {
      _ = try SSHProfileRecoveryEditorValues(
        displayName: "Host",
        address: unsafeAddress,
        fieldMarkers: [maximalMarker]
      )
    }
  }

  @Test
  func recoveryEditorClassifiesInitialAggregateReasonOverflowDeterministically() throws {
    let first = try SSHProfileRecoveryFieldMarker(
      field: .displayName,
      disposition: .invalidValueAvailable,
      reasonCodes: [
        .emptyDisplayName,
        .emptyAddress,
        .invalidRevision,
        .invalidIdentityFilePath,
        .invalidEnvironmentAssignment,
        .invalidLocalCommandPolicy,
        .invalidTimestampOrder,
        .invalidAuthenticationMode,
        .invalidSupportedOption,
      ]
    )
    let second = try SSHProfileRecoveryFieldMarker(
      field: .address,
      disposition: .invalidValueAvailable,
      reasonCodes: [
        .invalidCredentialLink,
        .invalidUsername,
        .invalidPort,
        .invalidSourceIdentity,
        .invalidSourceSpan,
        .invalidSourceProvenance,
        .tooManyContributingSpans,
        .valueTooLong,
      ]
    )

    #expect(throws: SSHProfileValidationError.tooManyFieldReasonCodes) {
      _ = try SSHProfileRecoveryEditorValues(
        displayName: "Host",
        address: "host.example.com",
        fieldMarkers: [first, second]
      )
    }
  }

  @Test
  func recoveryEnvironmentValuesAllowSafeInvalidTextButEnforceHardBounds() throws {
    let editable = try SSHProfileRecoveryEnvironmentValue(name: "BAD=NAME", value: "value")
    #expect(editable.name == "BAD=NAME")

    #expect(throws: SSHProfileValidationError.invalidEnvironmentAssignment) {
      _ = try SSHProfileRecoveryEnvironmentValue(
        name: String(repeating: "N", count: SSHProfileLimits.maxEnvironmentNameLength + 1),
        value: "value"
      )
    }
    #expect(throws: SSHProfileValidationError.invalidEnvironmentAssignment) {
      _ = try SSHProfileRecoveryEnvironmentValue(name: "NAME", value: "bad\0value")
    }
  }

  @Test
  func recoveryEditorDoesNotExposeUnboundedChildCollections() throws {
    let values = try SSHProfileRecoveryEditorValues(
      displayName: "Host",
      address: "host.example.com",
      identityFilePaths: Array(
        repeating: "~/.ssh/key",
        count: SSHProfileLimits.maxIdentityReferences + 1
      )
    )

    #expect(values.identityFilePaths == nil)
    let marker = try #require(values.fieldMarkers.first { $0.field == .identityFilePaths })
    #expect(marker.disposition == .unavailable)
    #expect(marker.reasonCodes == [.tooManyValues])
  }

  @Test
  func correctedRecoveryValuesBuildAValidatedSaveDraftSeparately() throws {
    let recoveryValues = try SSHProfileRecoveryEditorValues(
      displayName: "Host",
      address: " ",
      fieldMarkers: [
        try SSHProfileRecoveryFieldMarker(
          field: .address,
          disposition: .invalidValueAvailable,
          reasonCodes: [.emptyAddress]
        )
      ]
    )

    let corrected = try SSHProfileEditableDraft(
      displayName: try #require(recoveryValues.displayName),
      address: "host.example.com"
    )

    #expect(corrected.address == "host.example.com")
  }

  @Test
  func mutationOutcomesRemainTyped() {
    let mutation = SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>.stale

    #expect(mutation == .stale)
    #expect(
      SSHProfileMutationOutcome<SSHProfileMutationAcknowledgement>.failed(.transactionFailed)
        == .failed(.transactionFailed)
    )
  }

  private static func draft(
    permitLocalCommand: SSHYesNo?,
    localCommand: String?
  ) throws -> SSHProfileEditableDraft {
    try SSHProfileEditableDraft(
      displayName: "Host",
      address: "host.example.com",
      permitLocalCommand: permitLocalCommand,
      localCommand: localCommand
    )
  }
}
